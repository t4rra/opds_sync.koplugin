-- File downloads, download queue and sync batches for OPDS Sync.
local BD = require("ui/bidi")
local ConfirmBox = require("ui/widget/confirmbox")
local Device = require("device")
local DocSettings = require("docsettings")
local DocumentRegistry = require("document/documentregistry")
local FFIUtil = require("ffi/util")
local InfoMessage = require("ui/widget/infomessage")
local ProgressDialog = require("ui/progress_dialog")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local ltn12 = require("ltn12")
local socketutil = require("socketutil")
local url = require("socket.url")
local util = require("util")
local _ = require("gettext")
local N_ = _.ngettext
local T = FFIUtil.template
local Http = require("net.http")
local File = require("lib.file")
local Headers = require("lib.headers")
local Downloads = {}
local PROGRESS_REPORT_STEP = 256 * 1024
local MAX_PARALLEL = 3
local POLL_INTERVAL = 0.05
local PROGRESS_POLL_INTERVAL = 0.25
local DOWNLOAD_SCHEDULE_DELAY = 1
local DOWNLOAD_FRESHNESS_SECONDS = 300

local function markDirty(browser)
	if browser.markDirty then browser:markDirty() end
end

local function basename(path)
	return type(path) == "string" and path:match("([^/]+)$") or ""
end

-- Progress and result files live in KOReader's data directory, not /tmp (Android has none).
local run_counter = 0
local function newTempPath(prefix)
	local ok, DataStorage = pcall(require, "datastorage")
	local base = ok and DataStorage and ((DataStorage.getFullDataDir and DataStorage:getFullDataDir()) or DataStorage:getDataDir())
	if type(base) ~= "string" or base == "" then return nil end
	local dir = base .. "/cache/opds_sync"
	if not util.makePath(dir) then return nil end
	run_counter = run_counter + 1
	local path = string.format("%s/%s_%d_%d.tmp", dir, prefix, os.time(), run_counter)
	local handle = io.open(path, "w")
	if not handle then return nil end
	handle:close()
	return path
end

-- Progress line polled by the UI: index<TAB>total<TAB>bytes<TAB>done<TAB>name
local function writeProgressFile(path, index, total, bytes, name, done)
	local handle = path and io.open(path, "w")
	if not handle then return end
	handle:write(string.format("%d\t%d\t%d\t%d\t%s\n", index or 0, total or 0, bytes or 0, done or 0, name or ""))
	handle:close()
end

local function readProgressFile(path)
	local handle = path and io.open(path)
	if not handle then return nil end
	local line = handle:read("*l") or ""
	handle:close()
	local index, total, bytes, done, name = line:match("^(%d+)\t(%d+)\t(%d+)\t(%d+)\t(.*)$")
	if not index then return nil end
	return { index = tonumber(index), total = tonumber(total), bytes = tonumber(bytes), done = tonumber(done), name = name }
end

local function itemProgress(progress_path, index, total, name, base_bytes, done_count)
	if not progress_path then return nil, { bytes = 0 } end
	local base = base_bytes or 0
	writeProgressFile(progress_path, index, total, base, name, done_count or 0)
	local state = { bytes = 0, last_report = 0 }
	return function(bytes)
		if bytes < state.last_report then state.last_report = 0 end
		if bytes - state.last_report >= PROGRESS_REPORT_STEP then
			state.last_report = bytes
			writeProgressFile(progress_path, index, total, base + bytes, name, done_count or 0)
		end
		state.bytes = bytes
	end, state
end

local function showProgress(title, total, dismissable, initial)
	local dialog = ProgressDialog:new { title = title, dismissable = dismissable, total = total }
	if initial then dialog:reportProgress(initial) end
	UIManager:show(dialog)
	UIManager:forceRePaint()
	return dialog
end

local function finishProgressWatch(state)
	state.active = false
	if state.poll then UIManager:unschedule(state.poll) end
	UIManager:close(state.dialog)
	for _, path in ipairs(state.paths or {}) do
		pcall(os.remove, path)
	end
end

local function startProgressWatch(label, progress_path, total)
	local state = {
		active = true,
		dialog = showProgress(label, total, true),
		path = progress_path,
		paths = progress_path and { progress_path } or {},
	}
	if not progress_path then return state end
	state.poll = function()
		if not state.active then return end
		local data = readProgressFile(progress_path)
		if data then
			state.dialog:reportProgress({
				book = data.name,
				index = data.index,
				done = data.done,
				total = data.total or total,
				bytes = data.bytes,
			})
		end
		UIManager:scheduleIn(PROGRESS_POLL_INTERVAL, state.poll)
	end
	UIManager:scheduleIn(PROGRESS_POLL_INTERVAL, state.poll)
	return state
end

function Downloads.getFiletype(link)
	local href = type(link) == "table" and link.href or nil
	local extension = type(href) == "string" and href:gsub("[?#].*$", ""):match("%.([^./]+)$")
	if extension and DocumentRegistry:hasProvider("dummy." .. extension:lower()) then return extension:lower() end
	return File.mimeExtension(type(link) == "table" and link.type or nil, DocumentRegistry)
end

function Downloads.currentDir(browser)
	if browser.sync then return browser.settings.sync_dir end
	return G_reader_settings:readSetting("download_dir") or G_reader_settings:readSetting("home_dir")
		or Device.home_dir or G_reader_settings:readSetting("lastdir")
end

function Downloads.localPath(browser, filename, filetype, remote_url)
	local download_dir = Downloads.currentDir(browser)
	filename = filename and (filename .. "." .. filetype:lower()) or browser:getServerFileName(remote_url, filetype)
	filename = File.sanitize(filename, download_dir)
	filename = (download_dir ~= "/" and download_dir or "") .. "/" .. filename
	return File.fixUtf8(filename, "_")
end

local SAVED_PROP_KEYS = { "title", "authors", "series", "series_index", "language", "description" }

local function invalidateBookInfoCache(file)
	local ok, Event = pcall(require, "ui/event")
	if ok and Event and type(UIManager.broadcastEvent) == "function" then
		UIManager:broadcastEvent(Event:new("InvalidateMetadataCache", file))
	end
end

local function readBookProps(file)
	local document = DocumentRegistry:hasProvider(file) and DocumentRegistry:openDocument(file)
	if not document then return nil end
	local ok, props = pcall(function()
		if document.loadDocument and not document:loadDocument(false) then return nil end
		local book_props = document:getProps()
		book_props.pages = not document.loadDocument and document:getPageCount() or nil
		return book_props
	end)
	document:close()
	return ok and props or nil
end

-- Fill only metadata gaps the book does not provide; never overwrite its own values.
function Downloads.saveMetadata(file, metadata)
	if type(metadata) ~= "table" then return false end
	local ok, saved = pcall(function()
		if DocSettings:findCustomMetadataFile(file) then return false end
		local props = readBookProps(file)
		if not props then return false end
		local custom = {}
		for _, key in ipairs(SAVED_PROP_KEYS) do
			local value = metadata[key]
			local present = (type(value) == "number" and key == "series_index") or (type(value) == "string" and value:find("%S") ~= nil)
			local empty = props[key] == nil or (type(props[key]) == "string" and not props[key]:find("%S"))
			if present and empty then custom[key] = type(value) == "string" and util.trim(value) or value end
		end
		if next(custom) == nil then return false end
		local custom_settings = DocSettings.openSettingsFile()
		custom_settings:saveSetting("doc_props", props)
		custom_settings:saveSetting("custom_props", custom)
		return custom_settings:flushCustomMetadata(file) == true
	end)
	if not ok then logger.warn("Downloads:saveMetadata: could not save the metadata of", file, saved) end
	return ok and saved
end

local function fileSaveError(local_path, detail) UIManager:show(InfoMessage:new { text = T(_("Could not save file to:\n%1\n%2"), BD.filepath(local_path), detail) }) end

function Downloads.downloadFile(browser, local_path, remote_url, username, password, caller_callback, options)
	options = type(options) == "table" and options or {}
	logger.dbg("Downloading file", local_path, "from", remote_url)
	local basic_auth_origin = options.basic_auth_origin
	if basic_auth_origin == nil then basic_auth_origin = browser.root_catalog_url or false end
	local parsed = type(remote_url) == "string" and url.parse(remote_url)
	if not parsed or not parsed.host or (parsed.scheme ~= "http" and parsed.scheme ~= "https") then
		if not parsed or not parsed.host then logger.warn("Downloads:downloadFile: invalid download URL") end
		local error_text = parsed and parsed.host and T(_("Invalid protocol:\n%1"), parsed.scheme) or _("Invalid download URL.")
		UIManager:show(InfoMessage:new { text = error_text })
		return false
	end
	local work_path = options.stage_path or local_path
	-- Batches stage to .part and rename on success, so failures or cancellation leave no partial book.
	local file, open_error = io.open(work_path, "w")
	if not file then
		logger.warn("Downloads:downloadFile: could not open", work_path, open_error)
		fileSaveError(local_path, open_error and open_error:match(": ([^:]+)$") or open_error)
		return false
	end
	socketutil:set_timeout(socketutil.FILE_BLOCK_TIMEOUT, socketutil.FILE_TOTAL_TIMEOUT)
	local progress, first_request = options.progress, true
	-- Redirects are followed by net.http: credentials and catalog headers stay origin-scoped.
	local __, code, headers, status, info = Http.request({
		url = remote_url, headers = { ["Accept-Encoding"] = "identity" }, user = username, password = password,
	}, {
		basic_auth_origin = basic_auth_origin,
		sink = function()
			local handle, reopen_error = file, nil
			if not first_request then handle, reopen_error = io.open(work_path, "w") end
			if not handle then return nil, reopen_error end
			first_request = false
			local file_sink = ltn12.sink.file(handle)
			if not progress then return file_sink end
			local written = 0
			return function(chunk, err)
				if chunk then
					written = written + #chunk
					progress(written)
				end
				return file_sink(chunk, err)
			end
		end,
	})
	socketutil:reset_timeout()
	if code == 200 and work_path ~= local_path then
		local renamed, rename_error = os.rename(work_path, local_path)
		if not renamed then
			os.remove(work_path)
			logger.warn("Downloads:downloadFile: could not move download into place:", rename_error)
			fileSaveError(local_path, rename_error or "rename failed")
			return false
		end
	end
	if code == 200 then
		logger.dbg("File downloaded to", local_path)
		local metadata = type(options.metadata) == "table" and options.metadata
			or type(options.description) == "string" and { description = options.description } or nil
		if metadata and (not browser.settings or browser.settings.save_book_description ~= false) then
			Downloads.saveMetadata(local_path, metadata)
		end
		if caller_callback then caller_callback(local_path) end
		return true
	elseif code == 302 and info and type(info.url) == "string" and info.url:match("^https")
		and headers and headers.location and headers.location:match("^http[^s]") then
		os.remove(work_path)
		local text = T(
			_("Insecure HTTPS → HTTP downgrade attempted by redirect from:\n\n'%1'\n\nto\n\n'%2'.\n\nPlease inform the server administrator that many clients disallow this because it could be a downgrade attack."),
			BD.url(info.url), BD.url(headers.location)
		)
		UIManager:show(InfoMessage:new { icon = "notice-warning", text = text })
	else
		os.remove(work_path)
		logger.dbg("Downloads:downloadFile: Request failed:", status or code, headers)
		fileSaveError(local_path, status or code or "network unreachable")
	end
	return false
end

function Downloads.checkDownloadFile(browser, local_path, remote_url, username, password, caller_callback, options)
	local download_options = {}
	for key, value in pairs(options or {}) do
		download_options[key] = value
	end
	-- Capture credential provenance before the delayed download or later catalog navigation.
	if download_options.basic_auth_origin == nil then
		download_options.basic_auth_origin = browser.root_catalog_url or false
	end
	local function download()
		UIManager:scheduleIn(DOWNLOAD_SCHEDULE_DELAY, function()
			local name = basename(local_path)
			local dialog = showProgress(name, nil, false, { book = name, bytes = 0 })
			download_options.progress = function(bytes) dialog:reportProgress({ bytes = bytes }) end
			local ok = Downloads.downloadFile(browser, local_path, remote_url, username, password, caller_callback, download_options)
			if ok then invalidateBookInfoCache(local_path) end
			UIManager:close(dialog)
		end)
	end
	if lfs.attributes(local_path) then
		UIManager:show(ConfirmBox:new {
			text = T(_("The file %1 already exists. Do you want to overwrite it?"), BD.filepath(local_path)),
			ok_text = _("Overwrite"), ok_callback = download,
		})
	else
		download()
	end
end

local function makeTask(index, item, origin)
	return {
		index = index,
		item = item,
		stage_path = item.file .. ".part",
		options = {
			metadata = item.metadata or (item.info and { description = item.info }),
			basic_auth_origin = origin,
		},
	}
end

local ok_ffi, ffi = pcall(require, "ffi")
if not ok_ffi then ffi = nil end

-- Parallel batches run in forked workers only inside a coroutine (Trapper:wrap), so the parent
-- can keep polling them while the UI stays responsive.
local function canRunParallel()
	return coroutine.running() ~= nil
		and type(FFIUtil.runInSubProcess) == "function"
		and type(FFIUtil.isSubProcessDone) == "function"
		and type(FFIUtil.terminateSubProcess) == "function"
end

-- On Linux, kill a worker if the UI process dies; a no-op elsewhere.
local function armParentDeathSignal(parent_pid)
	if not parent_pid then return true end
	local ok, alive = pcall(function()
		if type(ffi) ~= "table" or ffi.os ~= "Linux" then return true end
		require("ffi/posix_h")
		pcall(ffi.cdef, "int prctl(int, ...);")
		local word = ffi.typeof("unsigned long")
		if ffi.C.prctl(1, word(9), word(0), word(0), word(0)) ~= 0 then return true end
		return ffi.C.getppid() == parent_pid
	end)
	return (not ok) or alive ~= false
end

local function clearFile(path)
	if not path then return end
	local handle = io.open(path, "w")
	if handle then handle:close() end
end

-- Run up to MAX_PARALLEL workers pulling from a shared queue. Each slot reports through its own
-- progress/result files; result markers are written only after success.
local function runParallelDownloadBatch(browser, tasks, total, label)
	if not canRunParallel() or #tasks == 0 then return nil end
	local max_parallel = math.min(MAX_PARALLEL, #tasks)
	local progress_paths, result_paths, temp_paths = {}, {}, {}
	for slot = 1, max_parallel do
		progress_paths[slot] = newTempPath("download_progress")
		result_paths[slot] = newTempPath("download_result")
		if not progress_paths[slot] or not result_paths[slot] then
			for _, path in ipairs(temp_paths) do pcall(os.remove, path) end
			if progress_paths[slot] then pcall(os.remove, progress_paths[slot]) end
			if result_paths[slot] then pcall(os.remove, result_paths[slot]) end
			return nil
		end
		temp_paths[#temp_paths + 1] = progress_paths[slot]
		temp_paths[#temp_paths + 1] = result_paths[slot]
	end
	local parent_pid
	if ffi then
		pcall(function()
			require("ffi/posix_h")
			parent_pid = ffi.C.getpid()
		end)
	end
	local active = {}
	local success = {}
	local done_count, completed_bytes = 0, 0
	local seen = {}
	local next_task = 1
	local function collect(worker)
		local data = readProgressFile(progress_paths[worker.slot])
		if data and data.bytes then
			completed_bytes = completed_bytes + data.bytes
		end
		local handle = io.open(result_paths[worker.slot], "r")
		if handle then
			local line = handle:read("*l")
			handle:close()
			local index = line and tonumber(line:match("^%s*(%d+)%s*$"))
			if index and not success[index] then
				success[index] = true
				done_count = done_count + 1
			end
		end
		seen[worker.slot] = nil
	end
	local function spawn(slot, task)
		clearFile(progress_paths[slot])
		clearFile(result_paths[slot])
		seen[slot] = nil
		local progress_path, result_path = progress_paths[slot], result_paths[slot]
		local ok_pid, pid = pcall(FFIUtil.runInSubProcess, function()
			if parent_pid and not armParentDeathSignal(parent_pid) then return end
			local item = task.item
			local name = basename(item.file)
			local progress_cb, state = itemProgress(progress_path, task.index, total, name, 0, 0)
			local options = {
				metadata = task.options.metadata,
				basic_auth_origin = task.options.basic_auth_origin,
				progress = progress_cb,
				stage_path = task.stage_path,
			}
			local ok_item, ok = pcall(Downloads.downloadFile, browser, item.file, item.url,
				item.username, item.password, nil, options)
			if not ok_item then
				logger.warn("Downloads: parallel download failed:", item.file, ok)
				ok = false
			end
			if not ok and task.stage_path then pcall(os.remove, task.stage_path) end
			if progress_cb then
				writeProgressFile(progress_path, task.index, total, state.bytes or 0, name, 0)
			end
			if ok then
				local handle = io.open(result_path, "w")
				if handle then
					handle:write(tostring(task.index), "\n")
					handle:close()
				end
			end
		end)
		if ok_pid and pid then
			return { pid = pid, slot = slot, task = task, done = false }
		end
		return nil
	end
	-- Start the next queued task in the first free slot.
	local function spawn_next()
		if next_task > #tasks then return nil end
		for slot = 1, max_parallel do
			local busy = false
			for _, worker in ipairs(active) do
				if worker.slot == slot then
					busy = true
					break
				end
			end
			if not busy then
				local worker = spawn(slot, tasks[next_task])
				if worker then
					next_task = next_task + 1
					active[#active + 1] = worker
					return worker
				end
				return false
			end
		end
		return nil
	end
	while #active < max_parallel and next_task <= #tasks do
		if not spawn_next() then break end
	end
	if #active == 0 then
		for _, path in ipairs(temp_paths) do pcall(os.remove, path) end
		return nil
	end
	local dialog = ProgressDialog:new { title = label, dismissable = true, total = total }
	UIManager:show(dialog)
	UIManager:forceRePaint()
	local cancelled = false
	dialog.dismiss_callback = function()
		if cancelled then return end
		cancelled = true
		for _, worker in ipairs(active) do
			if not worker.done then
				if FFIUtil.isSubProcessDone(worker.pid) then
					worker.done = true
				else
					FFIUtil.terminateSubProcess(worker.pid)
				end
			end
		end
	end
	local function updateProgress()
		local total_bytes, latest = completed_bytes, nil
		for _, worker in ipairs(active) do
			local data = readProgressFile(progress_paths[worker.slot])
			if data then
				total_bytes = total_bytes + (data.bytes or 0)
				local stamp = string.format("%d\t%d\t%d\t%s", data.index or 0,
					data.total or 0, data.bytes or 0, data.name or "")
				if seen[worker.slot] ~= stamp then
					seen[worker.slot] = stamp
					latest = data
				end
			end
		end
		dialog:reportProgress({
			book = latest and latest.name or nil,
			index = latest and latest.index or nil,
			done = done_count,
			total = total,
			bytes = total_bytes,
		})
	end
	local co = coroutine.running()
	local function resume()
		coroutine.resume(co)
	end
	local update_every = math.max(1, math.floor(PROGRESS_POLL_INTERVAL / POLL_INTERVAL + 0.5))
	local ticks = 0
	while true do
		for i = #active, 1, -1 do
			local worker = active[i]
			if not worker.done and FFIUtil.isSubProcessDone(worker.pid) then
				worker.done = true
			end
			if worker.done then
				table.remove(active, i)
				collect(worker)
			end
		end
		if not cancelled then
			while #active < max_parallel and next_task <= #tasks do
				if not spawn_next() then break end
			end
		end
		ticks = ticks + 1
		if ticks >= update_every then
			updateProgress()
			ticks = 0
		end
		if #active == 0 then break end
		UIManager:scheduleIn(POLL_INTERVAL, resume)
		coroutine.yield()
	end
	updateProgress()
	finishProgressWatch({ dialog = dialog, paths = temp_paths })
	for _, task in ipairs(tasks) do
		if task.stage_path then pcall(os.remove, task.stage_path) end
	end
	local downloaded = {}
	for _, task in ipairs(tasks) do
		if success[task.index] then downloaded[task.item.file] = true end
	end
	return not cancelled, downloaded
end

-- Run tasks in parallel workers when available, otherwise sequentially in a Trapper subprocess
-- with a polled progress file.
local function runDownloads(browser, tasks, total, label)
	local completed, downloaded = runParallelDownloadBatch(browser, tasks, total, label)
	if completed ~= nil then return completed, downloaded end
	local progress_path = newTempPath("download_progress")
	local watch = startProgressWatch(label, progress_path, total)
	local completed_seq, downloaded_seq = Trapper:dismissableRunInSubprocess(function()
		local dl, done_count, base_bytes = {}, 0, 0
		for _, task in ipairs(tasks) do
			local item = task.item
			local name = basename(item.file)
			local progress_cb, state = itemProgress(progress_path, task.index, total, name, base_bytes, done_count)
			local options = {
				metadata = task.options.metadata,
				basic_auth_origin = task.options.basic_auth_origin,
				progress = progress_cb,
				stage_path = task.stage_path,
			}
			local ok_called, ok = pcall(Downloads.downloadFile, browser, item.file, item.url,
				item.username, item.password, nil, options)
			if not ok_called then
				logger.warn("Downloads: download failed:", item.file, ok)
				ok = false
			end
			if not ok and task.stage_path then pcall(os.remove, task.stage_path) end
			if progress_cb then
				writeProgressFile(progress_path, task.index, total, base_bytes + (state.bytes or 0), name, done_count)
			end
			if ok then
				dl[item.file] = true
				done_count = done_count + 1
			end
			base_bytes = base_bytes + (state.bytes or 0)
		end
		return dl
	end, watch.dialog)
	finishProgressWatch(watch)
	for _, task in ipairs(tasks) do
		if task.stage_path then pcall(os.remove, task.stage_path) end
	end
	return completed_seq, downloaded_seq
end

local function finishDownloadList(browser, downloaded)
	for file in pairs(downloaded or {}) do
		invalidateBookInfoCache(file)
	end
	local dl_count = #browser.downloads
	for i = dl_count, 1, -1 do
		local item = browser.downloads[i]
		if downloaded and downloaded[item.file] then
			table.remove(browser.downloads, i)
		else
			local attr = lfs.attributes(item.file)
			if attr and attr.size > 0 then
				table.remove(browser.downloads, i)
			elseif attr then
				os.remove(item.file)
			end
		end
	end
	dl_count = dl_count - #browser.downloads
	if dl_count > 0 then
		browser:updateDownloadListItemTable()
		browser.download_list_updated = true
		markDirty(browser)
		UIManager:show(InfoMessage:new { text = T(N_("1 book downloaded", "%1 books downloaded", dl_count), dl_count) })
	end
	return dl_count
end

function Downloads.downloadQueue(browser)
	for _, item in ipairs(browser.downloads) do
		if not item.basic_auth_origin and (item.username or item.password) then
			UIManager:show(InfoMessage:new { text = _("Some queued downloads have no saved catalog origin. Their username and password will not be sent. If authentication is required, remove these entries and add them again from their catalog.") })
			break
		end
	end
	local tasks = {}
	for index, item in ipairs(browser.downloads) do tasks[index] = makeTask(index, item, item.basic_auth_origin or false) end
	local __, downloaded = runDownloads(browser, tasks, #browser.downloads, _("Downloading… (tap to cancel)"))
	return finishDownloadList(browser, downloaded)
end

local function finishPendingSyncs(browser, dl_list, completed, downloaded, duplicate_list)
	for file in pairs(downloaded or {}) do
		invalidateBookInfoCache(file)
	end
	local is_duplicate = {}
	for _, item in ipairs(duplicate_list or {}) do is_duplicate[item.file] = true end
	local count = 0
	for i = #dl_list, 1, -1 do
		local item = dl_list[i]
		local was_downloaded = downloaded and downloaded[item.file]
		local attr = not was_downloaded and lfs.attributes(item.file) or nil
		if was_downloaded then
			table.remove(dl_list, i)
			count = count + 1
		elseif attr and attr.size > 0 then
			table.remove(dl_list, i)
			-- Count only files touched within the freshness window, excluding duplicates.
			if not is_duplicate[item.file] and attr.modification > os.time() - DOWNLOAD_FRESHNESS_SECONDS then
				count = count + 1
			end
		elseif attr then
			os.remove(item.file)
		end
	end
	local failed = {}
	for _, item in ipairs(dl_list) do failed[#failed + 1] = item end
	browser.sync_report = { downloaded = count, failed = failed, interrupted = not completed, duplicates = duplicate_list }
	markDirty(browser)
end

function Downloads.downloadPendingSyncs(browser, dl_list)
	local progress_total = 0
	browser.sync_report = nil
	local server_list = browser.sync_server_list or {}
	local duplicate_list, tasks = {}, {}
	for index, item in ipairs(dl_list) do
		if server_list[item.catalog] and lfs.attributes(item.file) and not browser.sync_force then
			duplicate_list[#duplicate_list + 1] = item
		elseif server_list[item.catalog] then
			progress_total = progress_total + 1
			tasks[#tasks + 1] = makeTask(index, item, item.catalog or false)
		end
	end
	local completed, downloaded = runDownloads(browser, tasks, progress_total, _("Downloading… (tap to cancel)"))
	finishPendingSyncs(browser, dl_list, completed, downloaded, duplicate_list)
end

function Downloads.addToQueue(browser, download_item)
	download_item.basic_auth_origin = Headers.originKey(browser.root_catalog_url) or false
	table.insert(browser.downloads, download_item)
	markDirty(browser)
end

function Downloads.removeFromQueue(browser, index)
	table.remove(browser.downloads, index)
	markDirty(browser)
end

function Downloads.clearQueue(browser)
	for i = #browser.downloads, 1, -1 do browser.downloads[i] = nil end
	browser.download_list_updated = true
	markDirty(browser)
end
return Downloads
