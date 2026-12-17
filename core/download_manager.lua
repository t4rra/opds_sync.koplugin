-- Download Manager for OPDS Browser: file downloads, queuing and progress tracking

local BD = require("ui/bidi")
local ConfirmBox = require("ui/widget/confirmbox")
local Device = require("device")
local DocSettings = require("docsettings")
local DocumentRegistry = require("document/documentregistry")
local InfoMessage = require("ui/widget/infomessage")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local ltn12 = require("ltn12")
local socket = require("socket")
local socketutil = require("socketutil")
local url = require("socket.url")
local util = require("util")
local FFIUtil = require("ffi/util")
local _ = require("gettext")
local N_ = _.ngettext
local T = FFIUtil.template

local DownloadProgressDialog = require("ui.dialogs.download_progress_dialog")

local Constants = require("models.constants")
local HttpClient = require("services.http_client")
local FileUtils = require("utils.file_utils")
local RequestHeaders = require("utils.request_headers")
local StateManager = require("core.state_manager")

local DownloadManager = {}
local PROGRESS_REPORT_STEP = 256 * 1024
local run_counter = 0

-- one progress line the UI polls: index<TAB>total<TAB>bytes<TAB>done<TAB>name
local function writeProgressFile(path, index, total, bytes, name, done)
	if not path then return end
	local handle = io.open(path, "w")
	if handle then
		handle:write(string.format("%d\t%d\t%d\t%d\t%s\n", index or 0, total or 0, bytes or 0, done or 0, name or ""))
		handle:close()
	end
end

local function readProgressFile(path)
	local handle = path and io.open(path)
	local line = handle and handle:read("*l")
	if handle then handle:close() end
	if not line then return nil end
	local index, total, bytes, done, name = line:match("^(%d+)\t(%d+)\t(%d+)\t(%d+)\t(.*)$")
	if index then
		return {
			index = tonumber(index), total = tonumber(total), bytes = tonumber(bytes),
			done = tonumber(done), name = name,
		}
	end
	-- Older sequence fallback line without the done count (kept for compatibility).
	local old_index, old_total, old_bytes, old_name = line:match("^(%d+)\t(%d+)\t(%d+)\t(.*)$")
	if not old_index then return nil end
	return {
		index = tonumber(old_index), total = tonumber(old_total), bytes = tonumber(old_bytes),
		done = 0, name = old_name,
	}
end

local function basename(file)
	local _, name = util.splitFilePathName(file or "")
	return name
end

-- Create directories along a path; lfs.mkdir only makes one level.
local function ensureDirectory(path)
	if lfs.attributes(path, "mode") == "directory" then
		return true
	end
	local current = path:sub(1, 1) == "/" and "" or nil
	for part in path:gmatch("[^/]+") do
		current = current and (current .. "/" .. part) or part
		if lfs.attributes(current, "mode") ~= "directory" then
			if not lfs.mkdir(current) then
				return false
			end
		end
	end
	return true
end

-- Progress/results live in KOReader's writable data directory, not /tmp: Android has no /tmp
-- and os.tmpname() raises there. The plugin cache directory also keeps them out of the sync folder.
local function tempDirectory()
	local ok, DataStorage = pcall(require, "datastorage")
	if not ok or type(DataStorage) ~= "table" then
		return nil
	end
	local ok_base, base = pcall(function()
		return (DataStorage.getFullDataDir and DataStorage:getFullDataDir()) or DataStorage:getDataDir()
	end)
	if not ok_base or type(base) ~= "string" or base == "" then
		return nil
	end
	local dir = base .. "/cache/opds_plus"
	if ensureDirectory(dir) then
		return dir
	end
	return nil
end

-- A unique scratch file under the plugin cache directory, created empty. Returns nil when the
-- data directory is unavailable (downloads still work, just without progress/parallel results).
local function newTempPath(prefix)
	local dir = tempDirectory()
	if not dir then
		return nil
	end
	run_counter = run_counter + 1
	local pointer = tostring({}):match("0x%x+") or "0"
	local path = string.format("%s/%s_%d_%d_%s.tmp", dir, prefix, os.time(), run_counter, pointer)
	local handle = io.open(path, "w")
	if not handle then
		return nil
	end
	handle:close()
	return path
end

-- Build the progress callback for one item: announce the book, then throttle byte writes.
-- The byte count resets to zero when a redirect re-opens the file; a smaller reading restarts the throttle.
-- `base_bytes` is progress already transferred by this worker on earlier items, so totals stay monotonic.
-- Returns nil without a progress file.
local function progressReporter(progress_path, index, total, name, base_bytes, done_count)
	if not progress_path then return nil end
	local base = base_bytes or 0
	local done = done_count or 0
	writeProgressFile(progress_path, index, total, base, name, done)
	local last_report = 0
	return function(bytes)
		if bytes < last_report then last_report = 0 end
		if bytes - last_report >= PROGRESS_REPORT_STEP then
			last_report = bytes
			writeProgressFile(progress_path, index, total, base + bytes, name, done)
		end
	end
end

local function finishProgressWatch(state)
	state.active = false
	if state.poll then
		UIManager:unschedule(state.poll)
	end
	UIManager:close(state.dialog)
	local paths = state.paths or (state.path and { state.path } or {})
	for _, path in ipairs(paths) do
		pcall(os.remove, path)
	end
end

-- Show the progress dialog for a batch and poll the temp file the subprocess reports through
local function startProgressWatch(label, progress_path, total)
	local dialog = DownloadProgressDialog:new { title = label, dismissable = true, total = total }
	UIManager:show(dialog)
	UIManager:forceRePaint()

	local state = { active = true, dialog = dialog, path = progress_path, paths = progress_path and { progress_path } or {} }
	if not progress_path then
		return state
	end

	local poll
	poll = function()
		if not state.active then return end
		local data = readProgressFile(progress_path)
		if data then
			dialog:reportProgress({
				book = data.name,
				index = data.index,
				done = data.done,
				total = data.total or total,
				bytes = data.bytes,
			})
		end
		UIManager:scheduleIn(Constants.UI_TIMING.PROGRESS_POLL_INTERVAL, poll)
	end
	UIManager:scheduleIn(Constants.UI_TIMING.PROGRESS_POLL_INTERVAL, poll)
	state.poll = poll
	return state
end

-- Extract filetype from an acquisition link
-- @param link table Acquisition link with href and type
-- @return string|nil File extension or nil if unsupported
function DownloadManager.getFiletype(link)
	local filetype = util.getFileNameSuffix(link.href)
	if not DocumentRegistry:hasProvider("dummy." .. filetype) then
		filetype = nil
	end
	return filetype or FileUtils.mimeExtension(link.type, DocumentRegistry)
end

-- Get the current download directory based on context
-- Without a download folder set, use the home folder like KOReader does since koreader/koreader#16263:
-- on a first launch the last folder is the hidden one holding the quickstart guide.
-- @param browser table OPDSBrowser instance
-- @return string Download directory path
function DownloadManager.getCurrentDownloadDir(browser)
	if browser.sync then
		return browser.settings.sync_dir
	else
		return G_reader_settings:readSetting("download_dir") or G_reader_settings:readSetting("home_dir")
			or Device.home_dir or G_reader_settings:readSetting("lastdir")
	end
end

-- Build local download path for a file
-- @param browser table OPDSBrowser instance
-- @param filename string|nil Desired filename (nil to use server filename)
-- @param filetype string File extension
-- @param remote_url string URL to download from
-- @return string Local file path
function DownloadManager.getLocalDownloadPath(browser, filename, filetype, remote_url)
	local download_dir = DownloadManager.getCurrentDownloadDir(browser)

	filename = filename and filename .. "." .. filetype:lower()
		or browser:getServerFileName(remote_url, filetype)
	filename = util.getSafeFilename(filename, download_dir)
	filename = (download_dir ~= "/" and download_dir or "") .. '/' .. filename
	return util.fixUtf8(filename, "_")
end

-- KOReader's Book information fields a catalog can fill in, in display order
local SAVED_PROP_KEYS = { "title", "authors", "series", "series_index", "language", "description" }

-- True when a book property is missing or blank
local function propEmpty(value)
	if value == nil then
		return true
	end
	return type(value) == "string" and not value:find("%S")
end

-- series_index may be a number; every other field is text
local function propPresent(value, key)
	if type(value) == "number" then
		return key == "series_index"
	end
	return type(value) == "string" and value:find("%S") ~= nil
end

-- Invalidate the cover browser's cached book info for a file, as KOReader does after a
-- metadata edit. It only re-reads a book when its row is missing and never notices a custom
-- metadata edit. UI process only; a no-op elsewhere.
local function invalidateBookInfoCache(file)
	local ok, Event = pcall(require, "ui/event")
	if ok and Event and type(UIManager.broadcastEvent) == "function" then
		UIManager:broadcastEvent(Event:new("InvalidateMetadataCache", file))
	end
end

-- Read the metadata KOReader shows for a book that has not been opened yet
-- @param file string Path of the book
-- @return table|nil Book properties, or nil if the book can't be read
local function readBookProps(file)
	local document = DocumentRegistry:hasProvider(file) and DocumentRegistry:openDocument(file)
	if not document then
		return nil
	end
	local ok, props = pcall(function()
		local pages
		if document.loadDocument then -- CreDocument: load only the metadata
			if not document:loadDocument(false) then
				return nil
			end
		else
			pages = document:getPageCount()
		end
		local book_props = document:getProps()
		book_props.pages = pages
		return book_props
	end)
	document:close()
	return ok and props or nil
end

-- Save catalog metadata for a downloaded book as KOReader custom metadata (shown in
-- Book information). Fills gaps only — the book's own values and the reader's edits always win.
-- @param file string Path of the downloaded book
-- @param metadata table|nil Catalog keys: title, authors, series, series_index, language, description
-- @return boolean True if something was saved
function DownloadManager.saveMetadata(file, metadata)
	if type(metadata) ~= "table" then
		return false
	end
	local ok, saved = pcall(function()
		if DocSettings:findCustomMetadataFile(file) then
			return false
		end
		local props = readBookProps(file)
		if not props then
			return false
		end
		local custom = {} -- gaps only; never overwrite the book
		for _, key in ipairs(SAVED_PROP_KEYS) do
			local value = metadata[key]
			if propPresent(value, key) and propEmpty(props[key]) then
				custom[key] = type(value) == "string" and util.trim(value) or value
			end
		end
		if next(custom) == nil then
			return false
		end
		local custom_settings = DocSettings.openSettingsFile()
		custom_settings:saveSetting("doc_props", props) -- KOReader keeps a copy of the original properties
		custom_settings:saveSetting("custom_props", custom)
		return custom_settings:flushCustomMetadata(file) == true
	end)
	if not ok then
		logger.warn("DownloadManager:saveMetadata: could not save the metadata of", file, saved)
	end
	return ok and saved
end

-- Like saveMetadata, for a bare description string. The book's own description and any custom metadata win.
-- @param file string Path of the downloaded book
-- @param description string|nil Plain text description
-- @return boolean True if the description was saved
function DownloadManager.saveDescription(file, description)
	if type(description) ~= "string" or not description:find("%S") then
		return false
	end
	return DownloadManager.saveMetadata(file, { description = description })
end

-- Download a file from remote URL to local path
-- @param browser table OPDSBrowser instance
-- @param local_path string Local file path to save to
-- @param remote_url string URL to download from
-- @param username string|nil Optional HTTP auth username
-- @param password string|nil Optional HTTP auth password
-- @param caller_callback function|nil Callback function on success
-- @param options table|nil Optional extras: metadata (plain-text table from the catalog entry — title, authors, series,
-- series_index, language, description — saved with the book), description (plain text from the catalog entry, kept for
-- queue entries written by an older release), progress (function(bytes) called as the file grows), stage_path (write
-- here first and rename to local_path only on success)
-- @return boolean True if download succeeded
function DownloadManager.downloadFile(browser, local_path, remote_url, username, password, caller_callback, options)
	logger.dbg("Downloading file", local_path, "from", remote_url)
	local code, headers, status, info
	local basic_auth_origin = options and options.basic_auth_origin
	if basic_auth_origin == nil then basic_auth_origin = browser.root_catalog_url or false end
	local parsed = type(remote_url) == "string" and url.parse(remote_url)
	if not parsed or not parsed.host then
		logger.warn("DownloadManager:downloadFile: invalid download URL")
		UIManager:show(InfoMessage:new { text = _("Invalid download URL.") })
		return false
	end

	local work_path = type(options) == "table" and options.stage_path or local_path
	if parsed.scheme == "http" or parsed.scheme == "https" then
		-- Batch downloads write here first and rename to local_path on success. A cancelled or
		-- failed download then leaves no partial file that could be mistaken for a finished book.
		-- Create the file first so an unwritable path fails before the request is made
		local file, open_error = io.open(work_path, "w")
		if not file then
			logger.warn("DownloadManager:downloadFile: could not open", work_path, open_error)
			UIManager:show(InfoMessage:new {
				text = T(_("Could not save file to:\n%1\n%2"),
					BD.filepath(local_path),
					open_error and open_error:match(": ([^:]+)$") or open_error),
			})
			return false
		end
		socketutil:set_timeout(socketutil.FILE_BLOCK_TIMEOUT, socketutil.FILE_TOTAL_TIMEOUT)
		-- Follow redirects client-side: LuaSocket would drop same-server credentials and forward catalog headers elsewhere.
		-- The first request reuses the file opened above; after a redirect it is re-opened, truncating any partial body.
		local progress = type(options) == "table" and options.progress or nil
		local first_request = true
		code, headers, status, info = socket.skip(1, HttpClient.request({
			url      = remote_url,
			headers  = { ["Accept-Encoding"] = "identity" },
			user     = username,
			password = password,
		}, {
			basic_auth_origin = basic_auth_origin,
			sink = function()
				---@type file*?
				local handle = file
				if not first_request then
					local reopen_error
					handle, reopen_error = io.open(work_path, "w")
					if not handle then
						return nil, reopen_error
					end
				end
				first_request = false
				local file_sink = ltn12.sink.file(handle)
				if not progress then
					return file_sink
				end
				local written = 0
				return function(chunk, err)
					if chunk then
						written = written + #chunk
						progress(written)
					end
					return file_sink(chunk, err)
				end
			end,
		}))
		socketutil:reset_timeout()
		if code == 200 and work_path ~= local_path then
			local renamed, rename_error = os.rename(work_path, local_path)
			if not renamed then
				util.removeFile(work_path)
				logger.warn("DownloadManager:downloadFile: could not move download into place:", rename_error)
				UIManager:show(InfoMessage:new {
					text = T(_("Could not save file to:\n%1\n%2"),
						BD.filepath(local_path), rename_error or "rename failed"),
				})
				return false
			end
		end
	else
		UIManager:show(InfoMessage:new {
			text = T(_("Invalid protocol:\n%1"), parsed.scheme),
		})
		return false
	end

	if code == 200 then
		logger.dbg("File downloaded to", local_path)
		local save_metadata = not browser.settings or browser.settings.save_book_description ~= false
		if save_metadata and options then
			local metadata = options.metadata
			if type(metadata) ~= "table" and type(options.description) == "string" then
				-- queue entries written by an older release carry only the description
				metadata = { description = options.description }
			end
			if type(metadata) == "table" then
				DownloadManager.saveMetadata(local_path, metadata)
			end
		end
		if caller_callback then
			caller_callback(local_path)
		end
		return true
	elseif code == Constants.HTTP_STATUS.FOUND and info.url:match("^https")
		and headers and headers.location and headers.location:match("^http[^s]") then
		util.removeFile(work_path)
		UIManager:show(InfoMessage:new {
			text = T(_("Insecure HTTPS → HTTP downgrade attempted by redirect from:\n\n'%1'\n\nto\n\n'%2'.\n\nPlease inform the server administrator that many clients disallow this because it could be a downgrade attack."),
				BD.url(info.url), BD.url(headers.location)),
			icon = "notice-warning",
		})
	else
		util.removeFile(work_path)
		logger.dbg("DownloadManager:downloadFile: Request failed:", status or code)
		logger.dbg("DownloadManager:downloadFile: Response headers:", headers)
		UIManager:show(InfoMessage:new {
			text = T(_("Could not save file to:\n%1\n%2"),
				BD.filepath(local_path),
				status or code or "network unreachable"),
		})
	end

	return false
end

-- Check if file exists and prompt user, then download
-- @param browser table OPDSBrowser instance
-- @param local_path string Local file path to save to
-- @param remote_url string URL to download from
-- @param username string|nil Optional HTTP auth username
-- @param password string|nil Optional HTTP auth password
-- @param caller_callback function|nil Callback function on success
-- @param options table|nil Optional extras, see downloadFile
function DownloadManager.checkDownloadFile(browser, local_path, remote_url, username, password, caller_callback, options)
	local download_options = {}
	for key, value in pairs(options or {}) do download_options[key] = value end
	if download_options.basic_auth_origin == nil then
		download_options.basic_auth_origin = browser.root_catalog_url or false
	end
	local function download()
		UIManager:scheduleIn(Constants.UI_TIMING.DOWNLOAD_SCHEDULE_DELAY, function()
			local name = basename(local_path)
			local dialog = DownloadProgressDialog:new { title = name, dismissable = false }
			dialog:reportProgress({ book = name, bytes = 0 })
			UIManager:show(dialog)
			UIManager:forceRePaint()
			download_options.progress = function(bytes)
				dialog:reportProgress({ bytes = bytes })
			end
			local ok = DownloadManager.downloadFile(browser, local_path, remote_url, username, password, caller_callback, download_options)
			if ok then
				invalidateBookInfoCache(local_path)
			end
			UIManager:close(dialog)
		end)
	end

	if lfs.attributes(local_path) then
		UIManager:show(ConfirmBox:new {
			text = T(_("The file %1 already exists. Do you want to overwrite it?"), BD.filepath(local_path)),
			ok_text = _("Overwrite"),
			ok_callback = function()
				download()
			end,
		})
	else
		download()
	end
end

local ok_ffi, ffi = pcall(require, "ffi")
if not ok_ffi then ffi = nil end

-- Batches can run side-by-side in forked workers only when the caller is in a coroutine (as
-- Trapper:wrap makes it) so the UI keeps running while the parent polls the workers.
local function canRunParallel()
	return coroutine.running() ~= nil
		and type(FFIUtil.runInSubProcess) == "function"
		and type(FFIUtil.isSubProcessDone) == "function"
		and type(FFIUtil.terminateSubProcess) == "function"
end

-- Linux: kill the worker if the UI process dies. Harmless no-op elsewhere.
local function armParentDeathSignal(parent_pid)
	if not parent_pid then return true end
	local ok, alive = pcall(function()
		if type(ffi) ~= "table" or ffi.os ~= "Linux" then
			return true
		end
		require("ffi/posix_h")
		pcall(ffi.cdef, "int prctl(int, ...);")
		local word = ffi.typeof("unsigned long")
		if ffi.C.prctl(1, word(9), word(0), word(0), word(0)) ~= 0 then
			return true
		end
		return ffi.C.getppid() == parent_pid
	end)
	if not ok then return true end
	return alive ~= false
end

local function downloadOptionsFor(item, basic_auth_origin)
	return {
		metadata = item.metadata or (item.info and { description = item.info }),
		basic_auth_origin = basic_auth_origin,
	}
end

local function clearFile(path)
	if not path then return end
	local handle = io.open(path, "w")
	if handle then
		handle:close()
	end
end

-- Download tasks in up to Constants.DOWNLOAD.MAX_PARALLEL workers, showing live aggregate progress.
-- Workers pull from a shared queue rather than a fixed round-robin split: whenever a slot finishes,
-- the parent starts the next unstarted task in that slot. Each task has index, item, stage_path and
-- options (metadata/basic_auth_origin). Results are written by workers as success-marker lines, and a
-- killed worker therefore never leaves a half-written result.
-- @param browser table OPDSBrowser instance
-- @param tasks table Download tasks
-- @param total number Total number of downloadable items in the batch (for "N of M done")
-- @param label string Dialog title
-- @return boolean|nil completed, table|nil downloaded; completed is nil when parallel startup is unavailable
local function runParallelDownloadBatch(browser, tasks, total, label)
	if not canRunParallel() or #tasks == 0 then
		return nil
	end
	local max_parallel = math.min(Constants.DOWNLOAD.MAX_PARALLEL or 1, #tasks)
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
	local done_count = 0
	local completed_bytes = 0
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
		local progress_path = progress_paths[slot]
		local result_path = result_paths[slot]
		local ok_pid, pid = pcall(FFIUtil.runInSubProcess, function()
			if parent_pid and not armParentDeathSignal(parent_pid) then
				return
			end
			local item = task.item
			local name = basename(item.file)
			local raw_progress = progressReporter(progress_path, task.index, total, name, 0, 0)
			local reported = 0
			local progress_cb
			if raw_progress then
				progress_cb = function(bytes)
					if bytes < reported then reported = 0 end
					reported = bytes
					raw_progress(bytes)
				end
			end
			local options = {
				metadata = task.options.metadata,
				basic_auth_origin = task.options.basic_auth_origin,
				progress = progress_cb,
				stage_path = task.stage_path,
			}
			local ok_item, ok = pcall(function()
				return DownloadManager.downloadFile(browser, item.file, item.url, item.username, item.password, nil, options)
			end)
			if not ok_item then
				logger.warn("DownloadManager: parallel download failed:", item.file, ok)
				ok = false
			end
			if not ok and task.stage_path then
				pcall(os.remove, task.stage_path)
			end
			if raw_progress then
				writeProgressFile(progress_path, task.index, total, reported, name, 0)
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

	-- Start the next queued task in the first free slot. Returns the worker, false when forking
	-- failed, or nil when the queue is empty.
	local function spawn_next()
		if next_task > #tasks then
			return nil
		end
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

	local dialog = DownloadProgressDialog:new { title = label, dismissable = true, total = total }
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
		local total_bytes = completed_bytes
		local latest
		for _, worker in ipairs(active) do
			local data = readProgressFile(progress_paths[worker.slot])
			if data then
				total_bytes = total_bytes + (data.bytes or 0)
				local stamp = string.format("%d\t%d\t%d\t%s",
					data.index or 0, data.total or 0, data.bytes or 0, data.name or "")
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
	local function resume() coroutine.resume(co) end
	local poll_interval = Constants.DOWNLOAD.POLL_INTERVAL or Constants.UI_TIMING.PROGRESS_POLL_INTERVAL
	local update_every = math.max(1, math.floor(
		Constants.UI_TIMING.PROGRESS_POLL_INTERVAL / poll_interval + 0.5))
	local ticks = 0
	while true do
		for i = #active, 1, -1 do
			local worker = active[i]
			if not worker.done then
				local done = FFIUtil.isSubProcessDone(worker.pid)
				if done then
					worker.done = true
				end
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
		UIManager:scheduleIn(poll_interval, resume)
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

local function finishDownloadList(browser, downloaded)
	for file in pairs(downloaded or {}) do
		invalidateBookInfoCache(file)
	end

	local dl_count = #browser.downloads
	for i = dl_count, 1, -1 do
		local item = browser.downloads[i]
		if downloaded and downloaded[item.file] then
			table.remove(browser.downloads, i)
		else -- if subprocess has been interrupted, check for the downloaded file
			local attr = lfs.attributes(item.file)
			if attr then
				if attr.size > 0 then
					table.remove(browser.downloads, i)
				else -- incomplete download
					os.remove(item.file)
				end
			end
		end
	end

	dl_count = dl_count - #browser.downloads
	if dl_count > 0 then
		browser:updateDownloadListItemTable()
		browser.download_list_updated = true
		StateManager.getInstance():markDirty()
		UIManager:show(InfoMessage:new {
			text = T(N_("1 book downloaded", "%1 books downloaded", dl_count), dl_count)
		})
	end

	return dl_count
end

-- Download all items in the download queue
-- @param browser table OPDSBrowser instance
-- @return number Count of successfully downloaded files
function DownloadManager.downloadDownloadList(browser)
	for __, item in ipairs(browser.downloads) do
		if not item.basic_auth_origin and (item.username or item.password) then
			UIManager:show(InfoMessage:new {
				text = _("Some queued downloads have no saved catalog origin. Their username and password will not be sent. If authentication is required, remove these entries and add them again from their catalog."),
			})
			break
		end
	end
	local total = #browser.downloads
	local tasks = {}
	for index, item in ipairs(browser.downloads) do
		tasks[index] = {
			index = index,
			item = item,
			file = item.file,
			stage_path = item.file .. ".part",
			options = downloadOptionsFor(item, item.basic_auth_origin or false),
		}
	end
	local completed, downloaded = runParallelDownloadBatch(browser, tasks, total, _("Downloading… (tap to cancel)"))
	if completed ~= nil then
		return finishDownloadList(browser, downloaded)
	end

	local progress_path = newTempPath("download_progress")
	local watch = startProgressWatch(_("Downloading… (tap to cancel)"), progress_path, total)

	local _, downloaded_seq = Trapper:dismissableRunInSubprocess(function()
		local dl = {}
		local done_count, base_bytes = 0, 0
		for index, item in ipairs(browser.downloads) do
			local name = basename(item.file)
			local raw_progress = progressReporter(progress_path, index, total, name, base_bytes, done_count)
			local reported, progress = 0, nil
			if raw_progress then
				progress = function(bytes)
					if bytes < reported then reported = 0 end
					reported = bytes
					raw_progress(bytes)
				end
			end
			if DownloadManager.downloadFile(browser, item.file, item.url, item.username, item.password, nil,
				{
					metadata = item.metadata or (item.info and { description = item.info }),
					basic_auth_origin = item.basic_auth_origin or false,
					progress = progress,
				}) then
				dl[item.file] = true
				done_count = done_count + 1
			end
			base_bytes = base_bytes + reported
		end
		return dl
	end, watch.dialog)

	finishProgressWatch(watch)
	return finishDownloadList(browser, downloaded_seq)
end

local function finishPendingSyncs(browser, dl_list, completed, downloaded, duplicate_list)
	for file in pairs(downloaded or {}) do
		invalidateBookInfoCache(file)
	end

	-- A book that was already on the device is not one this run downloaded, however recent its file is
	local is_duplicate = {}
	for _, item in ipairs(duplicate_list or {}) do
		is_duplicate[item.file] = true
	end

	local dl_count = 0
	local dl_size = #dl_list
	local downloaded_items = {}
	for i = dl_size, 1, -1 do
		local item = dl_list[i]
		if downloaded and downloaded[item.file] then
			dl_count = dl_count + 1
			table.insert(downloaded_items, item)
			table.remove(dl_list, i)
		else -- if subprocess has been interrupted, check for the downloaded file
			local attr = lfs.attributes(item.file)
			if attr then
				if attr.size > 0 then
					table.remove(dl_list, i)
					-- Only count files touched within the freshness window
					if not is_duplicate[item.file]
						and attr.modification > os.time() - Constants.SYNC.DOWNLOAD_FRESHNESS_SECONDS then
						dl_count = dl_count + 1
						table.insert(downloaded_items, item)
					end
				else -- incomplete download
					os.remove(item.file)
				end
			end
		end
	end

	-- Whatever is left in dl_list is what failed, was cancelled or belonged to another catalog
	local failed = {}
	for _, item in ipairs(dl_list) do
		table.insert(failed, item)
	end

	local report = {
		count = dl_count,
		downloaded = downloaded_items,
		failed = failed,
		interrupted = not completed,
		duplicates = duplicate_list,
	}
	browser.sync_report = report

	StateManager.getInstance():markDirty()
	return duplicate_list
end

-- Download pending sync items
-- @param browser table OPDSBrowser instance
-- @param dl_list table List of items to download
-- @return table|nil List of duplicate files or nil; the outcome is stashed on browser.sync_report
-- ({ count, downloaded, failed, interrupted, duplicates }) for the summary dialog to read
function DownloadManager.downloadPendingSyncs(browser, dl_list)
	local progress_total = 0
	browser.sync_report = nil

	local duplicate_list = {}
	local tasks = {}
	for index, item in ipairs(dl_list) do
		if browser.sync_server_list[item.catalog] then
			if lfs.attributes(item.file) and not browser.sync_force then
				table.insert(duplicate_list, item)
			else
				progress_total = progress_total + 1
				tasks[#tasks + 1] = {
					index = index,
					item = item,
					file = item.file,
					stage_path = item.file .. ".part",
					options = downloadOptionsFor(item, item.catalog or false),
				}
			end
		end
	end
	local completed_parallel, downloaded_parallel = runParallelDownloadBatch(browser, tasks, progress_total, _("Downloading… (tap to cancel)"))
	if completed_parallel ~= nil then
		return finishPendingSyncs(browser, dl_list, completed_parallel, downloaded_parallel, duplicate_list)
	end

	local progress_path = newTempPath("download_progress")
	local watch = startProgressWatch(_("Downloading… (tap to cancel)"), progress_path, progress_total)

	local completed, downloaded, duplicate_list_seq = Trapper:dismissableRunInSubprocess(function()
		local dl = {}
		local dupe_list = {}
		local done_count, base_bytes = 0, 0
		for index, item in ipairs(dl_list) do
			if browser.sync_server_list[item.catalog] then
				if lfs.attributes(item.file) and not browser.sync_force then
					table.insert(dupe_list, item)
				else
					local name = basename(item.file)
					local raw_progress = progressReporter(progress_path, index, progress_total, name, base_bytes, done_count)
					local reported, progress = 0, nil
					if raw_progress then
						progress = function(bytes)
							if bytes < reported then reported = 0 end
							reported = bytes
							raw_progress(bytes)
						end
					end
					if DownloadManager.downloadFile(browser, item.file, item.url, item.username, item.password, nil,
						{
							metadata = item.metadata or (item.info and { description = item.info }),
							basic_auth_origin = item.catalog or false,
							progress = progress,
						}) then
						dl[item.file] = true
						done_count = done_count + 1
					end
					base_bytes = base_bytes + reported
				end
			end
		end
		return dl, dupe_list
	end, watch.dialog)

	finishProgressWatch(watch)
	return finishPendingSyncs(browser, dl_list, completed, downloaded, duplicate_list_seq)
end

-- Add item to download queue
-- @param browser table OPDSBrowser instance
-- @param download_item table Item with file, url, username, password, info (plain-text description,
-- kept for the downloads list), metadata (plain-text table saved with the book), catalog
function DownloadManager.addToDownloadQueue(browser, download_item)
	download_item.basic_auth_origin = RequestHeaders.originKey(browser.root_catalog_url) or false
	table.insert(browser.downloads, download_item)
	StateManager.getInstance():markDirty()
end

-- Remove item from download queue
-- @param browser table OPDSBrowser instance
-- @param index number Index of item to remove
function DownloadManager.removeFromDownloadQueue(browser, index)
	table.remove(browser.downloads, index)
	StateManager.getInstance():markDirty()
end

-- Clear all items from download queue
-- @param browser table OPDSBrowser instance
function DownloadManager.clearDownloadQueue(browser)
	for i in ipairs(browser.downloads) do
		browser.downloads[i] = nil
	end
	browser.download_list_updated = true
	StateManager.getInstance():markDirty()
end

return DownloadManager
