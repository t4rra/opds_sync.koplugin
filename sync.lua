-- Catalog sync: settings dialogs, feed scanning, mirror reconciliation and summary.
local Device = require("device")
local ButtonDialog = require("ui/widget/buttondialog")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local SpinWidget = require("ui/widget/spinwidget")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local util = require("util")
local _ = require("gettext")
local N_ = _.ngettext
local T = require("ffi/util").template
local Downloads = require("downloads")
local Mirror = require("mirror")
local Entry = require("feed.entry")
local Sync = {}
local DEFAULT_MAX_DOWNLOADS = 50
local MAX_DOWNLOADS_LIMIT = 1000
local DOWNLOAD_STEP = 10
local DOWNLOAD_HOLD_STEP = 50

local function markDirty(browser) if browser.markDirty then browser:markDirty() end end

local function showInfo(text) UIManager:show(InfoMessage:new { text = text }) end

local function setSetting(browser, key, value)
	browser.settings[key] = value
	markDirty(browser)
end

function Sync.showMaxSyncDialog(browser)
	UIManager:show(SpinWidget:new {
		title_text = _("Set maximum sync size"), info_text = _("Set the max number of books to download at a time"),
		value = browser.settings.sync_max_dl or DEFAULT_MAX_DOWNLOADS, value_min = 0, value_max = MAX_DOWNLOADS_LIMIT,
		value_step = DOWNLOAD_STEP, value_hold_step = DOWNLOAD_HOLD_STEP, default_value = DEFAULT_MAX_DOWNLOADS,
		wrap = true, ok_text = _("Save"), callback = function(spin) setSetting(browser, "sync_max_dl", spin.value) end,
	})
end

function Sync.showSyncDirChooser(browser)
	local force_dir = Device:isAndroid() and Device.home_dir or nil
	require("ui/downloadmgr"):new {
		onConfirm = function(inbox)
			logger.info("set opds sync folder", inbox)
			setSetting(browser, "sync_dir", inbox)
		end,
	}:chooseDir(force_dir)
end

function Sync.showFiletypesDialog(browser)
	local dialog
	local function save()
		local str = dialog:getInputText()
		setSetting(browser, "filetypes", str ~= "" and str or nil)
		UIManager:close(dialog)
	end
	dialog = InputDialog:new {
		title = _("File types to sync"), description = _("A comma separated list of desired filetypes"),
		input_hint = _("epub, mobi"), input = browser.settings.filetypes,
		buttons = { {
			{ text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
			{ text = _("Save"), is_enter_default = true, callback = save },
		} },
	}
	UIManager:show(dialog)
	dialog:onShowKeyboard()
end

function Sync.parseFiletypes(filetypes_str)
	if not filetypes_str then return nil end
	local list = {}
	for filetype in (filetypes_str .. ","):gmatch("([^,]*),") do
		filetype = util.trim(filetype):lower()
		list[filetype] = filetype ~= "" and true or nil
	end
	return next(list) and list or nil
end

function Sync.checkAndStartSync(browser, server_idx)
	if not browser.settings.sync_dir then
		return showInfo(_("Please choose a folder for sync downloads first.\n\nOpen the menu at the top left of the list of catalogs and tap \"Set sync folder\"."))
	end
	local servers_to_sync = {}
	if server_idx then
		servers_to_sync[1] = browser.servers[server_idx - 1]
	else
		for _, server in ipairs(browser.servers) do
			if server.sync or server.mirror then servers_to_sync[#servers_to_sync + 1] = server end
		end
	end
	if #servers_to_sync == 0 then
		return showInfo(_("No catalogs are set to sync.\n\nLong-press a catalog, tap Edit and tick “Sync catalog”."))
	end
	browser.sync, browser.mirror_results, browser.sync_report = true, {}, nil
	local info = InfoMessage:new { text = _("Synchronizing lists…") }
	UIManager:show(info)
	UIManager:forceRePaint()
	local ok, err = pcall(function() for _, server in ipairs(servers_to_sync) do Sync.fillPendingSyncs(browser, server) end end)
	Sync.prunePendingSyncs(browser)
	Sync.pruneMirrorManifests(browser)
	UIManager:close(info)
	browser.sync = false
	if not ok then
		logger.err("OPDS Sync: sync failed:", err)
		Sync.showSyncSummary(browser, err)
		return
	end
	if #browser.pending_syncs > 0 then
		Trapper:wrap(function() Sync.downloadPendingSyncs(browser) end)
	else
		Sync.showSyncSummary(browser)
	end
end

local function queuePending(browser, file, url, source, entry, metadata_source, identity)
	local item = {
		file = file, url = url, username = browser.root_catalog_username, password = browser.root_catalog_password,
		catalog = source.url, info = Entry.getDescription(metadata_source), metadata = Entry.getMetadata(metadata_source),
	}
	if identity then item.mirror, item.mirror_identity = true, identity end
	browser.pending_syncs[#browser.pending_syncs + 1] = item
end

function Sync.fillPendingSyncs(browser, server)
	browser.root_catalog_password, browser.root_catalog_raw_names = server.password, server.raw_names
	browser.root_catalog_username, browser.root_catalog_title = server.username, server.title
	browser.root_catalog_url, browser.sync_server = server.url, server
	browser.sync_server_list = browser.sync_server_list or {}
	browser.sync_max_dl = browser.settings.sync_max_dl or DEFAULT_MAX_DOWNLOADS
	browser.sync_server_list[server.url] = true
	local file_list = Sync.parseFiletypes(browser.settings.filetypes)
	if server.mirror then
		Sync.fillMirrorPendingSyncs(browser, server, file_list)
		return
	end
	local new_last_download, dl_count = nil, 1
	for i, entry in ipairs(Sync.getSyncDownloadList(browser) or {}) do
		local item = entry
		if entry.url then
			local sub_table = Sync.getSyncDownloadList(browser, entry.url) or {}
			if #sub_table > 0 then item = sub_table[2] or sub_table[1] end
		end
		for j, link in ipairs(item.acquisitions) do
			if i == 1 and j == 1 then new_last_download = link.href end
			local filetype = Downloads.getFiletype(link)
			if filetype and (not file_list or file_list[filetype:lower()]) then
				if dl_count <= browser.sync_max_dl then
					local file = browser:getLocalDownloadPath(browser:getFileName(entry), filetype, link.href)
					queuePending(browser, file, link.href, server, entry, item)
					dl_count = dl_count + 1
				end
				break
			end
		end
	end
	if new_last_download then
		logger.dbg("Updating opds last download for server", server.title, "to", new_last_download)
		browser:updateFieldInCatalog(server, "last_download", new_last_download)
	end
end

function Sync.fillMirrorPendingSyncs(browser, server, file_list)
	local sync_dir = browser.settings.sync_dir
	local max_dl = browser.sync_max_dl or DEFAULT_MAX_DOWNLOADS
	local manifest = Mirror.load(sync_dir)
	browser.mirror_results = browser.mirror_results or {}
	local desired_map, order, complete = Mirror.enumerate(browser, server.url)
	local full, desired = {}, {}
	for _, identity in ipairs(order) do
		local d = desired_map[identity]
		local filetype = Downloads.getFiletype(d.link)
		if filetype and (not file_list or file_list[filetype:lower()]) then
			local target = browser:getLocalDownloadPath(browser:getFileName(d.entry), filetype, d.link.href)
			full[identity], desired[identity] = { entry = d.entry, link = d.link, file = target }, true
		end
	end
	local result = complete and Mirror.reconcile(sync_dir, manifest, server.url, desired)
		or { deleted = {}, failed = {}, skipped = "incomplete" }
	if complete then Mirror.save(sync_dir, manifest) end
	local dl_count = 1
	for _, identity in ipairs(order) do
		local d = full[identity]
		if d and not lfs.attributes(d.file, "mode") and dl_count <= max_dl then
			queuePending(browser, d.file, d.link.href, server, d.entry, d.entry, identity)
			dl_count = dl_count + 1
		end
	end
	browser.mirror_results[server.url] = { deleted = result.deleted or {}, failed = result.failed or {}, skipped = result.skipped }
end

local function isOpdsEntry(entry)
	local entry_url = entry and entry.url
	return type(entry_url) == "string" and entry_url:sub(-5) == ".opds"
end

function Sync.getSyncDownloadList(browser, url_arg)
	local sync_table = {}
	local fetch_url = url_arg or browser.sync_server.url
	local max_dl = browser.sync_max_dl or DEFAULT_MAX_DOWNLOADS
	local last_download = browser.sync_server.last_download
	while #sync_table < max_dl do
		local sub_table = browser:genItemTableFromURL(fetch_url)
		if #sub_table == 0 then return sync_table end
		local count = 1
		while count < #sub_table and #sub_table[count].acquisitions == 0 and not isOpdsEntry(sub_table[count]) do count = count + 1 end
		local marker = sub_table[count]
		local acquisitions_empty = #marker.acquisitions == 0
		if acquisitions_empty and not isOpdsEntry(marker) then return sync_table end
		local first_href = acquisitions_empty and marker.url or marker.acquisitions[1].href
		if not browser.sync_force and first_href == last_download then return nil end
		for i, entry in ipairs(sub_table) do
			local href = acquisitions_empty and (i >= count and entry.url or nil)
				or (entry.acquisitions[1] and entry.acquisitions[1].href)
			if href and not browser.sync_force and href == last_download then return sync_table end
			if href then sync_table[#sync_table + 1] = entry end
		end
		local next_href = type(sub_table.hrefs) == "table" and sub_table.hrefs.next
		if not next_href then break end
		fetch_url = next_href
	end
	return sync_table
end

function Sync.downloadPendingSyncs(browser)
	local dl_list = browser.pending_syncs
	local before = {}
	for _, item in ipairs(dl_list) do before[item] = true end
	Downloads.downloadPendingSyncs(browser, dl_list)
	local skipped_duplicates = {}
	for _, item in ipairs(browser.sync_report and browser.sync_report.duplicates or {}) do skipped_duplicates[item.file] = true end
	local ok, err = pcall(Sync.trackMirrorDownloads, browser, dl_list, before, skipped_duplicates)
	if not ok then logger.err("OPDS Sync: could not update the mirror manifest:", err) end
	Sync.showSyncSummary(browser)
end

-- Drop queue items that can never download: unflagged catalogs and duplicate target files.
function Sync.prunePendingSyncs(browser)
	local pending = browser.pending_syncs
	if type(pending) ~= "table" then return end
	local sync_catalogs = {}
	for _, server in ipairs(browser.servers or {}) do
		if server.sync or server.mirror then sync_catalogs[server.url] = true end
	end
	local seen, pruned = {}, 0
	for index = #pending, 1, -1 do
		local item = pending[index]
		local file = item and item.file
		if not file or not (item.catalog and sync_catalogs[item.catalog]) or seen[file] then
			table.remove(pending, index)
			pruned = pruned + 1
		else
			seen[file] = true
		end
	end
	if pruned > 0 then
		logger.info("OPDS Sync: dropped", pruned, "stale item(s) from the sync queue")
		markDirty(browser)
	end
end

-- Forget mirror manifests of catalogs no longer set to mirror; the books stay on disk.
function Sync.pruneMirrorManifests(browser)
	local sync_dir = browser.settings and browser.settings.sync_dir
	if not sync_dir then return end
	local mirror_catalogs = {}
	for _, server in ipairs(browser.servers or {}) do
		if server.mirror then mirror_catalogs[server.url] = true end
	end
	local manifest = Mirror.load(sync_dir)
	if type(manifest) ~= "table" or type(manifest.catalogs) ~= "table" then return end
	local pruned = {}
	for catalog_url in pairs(manifest.catalogs) do if not mirror_catalogs[catalog_url] then pruned[#pruned + 1] = catalog_url end end
	if #pruned == 0 then return end
	logger.info("OPDS Sync: forgetting mirror manifest for", table.concat(pruned, ", "))
	for _, catalog_url in ipairs(pruned) do manifest.catalogs[catalog_url] = nil end
	Mirror.save(sync_dir, manifest)
end

-- Adopt mirror items that left the queue (downloaded) into the manifest.
function Sync.trackMirrorDownloads(browser, dl_list, before, skipped_duplicates)
	local sync_dir = browser.settings and browser.settings.sync_dir
	if not sync_dir then return end
	local still = {}
	for _, item in ipairs(dl_list) do still[item] = true end
	local by_catalog = {}
	for item in pairs(before) do
		if item.mirror and not still[item] and not (skipped_duplicates and skipped_duplicates[item.file]) then
			by_catalog[item.catalog] = by_catalog[item.catalog] or {}
			table.insert(by_catalog[item.catalog], item)
		end
	end
	if next(by_catalog) == nil then return end
	local manifest = Mirror.load(sync_dir)
	for catalog_url, items in pairs(by_catalog) do Mirror.trackDownloads(manifest, sync_dir, catalog_url, items) end
	Mirror.save(sync_dir, manifest)
end

-- End-of-sync dialog: counts plus duplicate choices (Do nothing / Overwrite / Download copies).
function Sync.showSyncSummary(browser, sync_error)
	local report, results = browser.sync_report, browser.mirror_results
	browser.sync_report, browser.mirror_results = nil, {}
	local lines = {}
	local function add(line) lines[#lines + 1] = line end
	if sync_error then
		add(T(_("Sync failed:\n%1"), tostring(sync_error)))
		add("")
	end
	local function section(title, count)
		if count == 0 then return end
		if #lines > 0 and lines[#lines] ~= "" then add("") end
		add(T(N_("%1: %2 book", "%1: %2 books", count), title, count))
	end
	section(_("Added"), report and report.downloaded or 0)
	local removed, undeletable, skipped = 0, 0, {}
	for _, result in pairs(results or {}) do
		if type(result) == "table" then
			removed = removed + #(result.deleted or {})
			undeletable = undeletable + #(result.failed or {})
			if result.skipped then skipped[result.skipped] = true end
		end
	end
	section(_("Removed"), removed)
	section(_("Not downloaded"), report and report.failed and #report.failed or 0)
	local duplicates = report and report.duplicates or {}
	section(_("Already on the device"), #duplicates)
	if skipped.incomplete then add(_("Mirror sync: the catalog feed could not be fully read.")) end
	if skipped.empty then add(_("Mirror sync: the catalog feed is empty.")) end
	if undeletable > 0 then add(T(_("Mirror sync: %1 file(s) could not be deleted."), undeletable)) end
	if report and report.interrupted then add(_("Sync was cancelled; some books may be missing.")) end
	if #lines == 0 then add(_("Up to date.")) end
	local content = table.concat(lines, "\n")
	local viewer
	if #duplicates > 0 then
		local function redownload(transform)
			browser.sync_force = true
			for _, entry in ipairs(duplicates) do
				if transform then transform(entry) end
				browser.pending_syncs[#browser.pending_syncs + 1] = entry
			end
			Trapper:wrap(function() Sync.downloadPendingSyncs(browser) end)
			browser.sync_force = nil
		end
		local function choose(transform)
			UIManager:close(viewer)
			redownload(transform)
		end
		local function choice(text, callback) return { text = text, callback = callback } end
		viewer = ButtonDialog:new {
			title = content,
			buttons = { {
				choice(_("Do nothing"), function() UIManager:close(viewer) end), choice(_("Overwrite"), function() choose() end),
				choice(_("Download copies"), function()
					local copy_dir = (duplicates[1].file:match("^(.*/)[^/]*$") or "") .. "copies/"
					util.makePath(copy_dir)
					choose(function(entry)
						entry.file = copy_dir .. (entry.file:match("([^/]+)$") or entry.file)
					end)
				end),
			} },
		}
	else
		viewer = InfoMessage:new { text = content }
	end
	UIManager:show(viewer)
	return viewer
end
return Sync
