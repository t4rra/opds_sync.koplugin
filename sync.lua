-- Catalog sync: settings dialogs, feed scanning, mirror reconciliation and summary.
local Device = require("device")
local ButtonDialog = require("ui/widget/buttondialog")
local InfoMessage = require("ui/widget/infomessage")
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
local Tracking = require("tracking")
local Collections = require("collections")
local Entry = require("feed.entry")
local Sync = {}

local function markDirty(browser) if browser.markDirty then browser:markDirty() end end

local function showInfo(text) UIManager:show(InfoMessage:new { text = text }) end

local function setSetting(browser, key, value)
	browser.settings[key] = value
	markDirty(browser)
end

local function trackedBySameCollection(manifest, sync_dir, server, path, servers)
	for _, other in ipairs(servers or {}) do
		if other ~= server and other.url ~= server.url and other.collection and other.title == server.title then
			for _, tracked in ipairs(Tracking.files(manifest, sync_dir, other.url)) do
				if tracked == path then return true end
			end
		end
	end
	return false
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

function Sync.checkAndStartSync(browser, server_idx)
	if not browser.settings.sync_dir then
		return showInfo(_("Please choose a folder for sync downloads first.\n\nOpen the menu at the top left of the list of catalogs and tap \"Set sync folder\"."))
	end
	local servers_to_sync = {}
	if server_idx then
		local server = browser.servers[server_idx]
		if not server then
			return showInfo(_("No catalogs are set to sync.\n\nLong-press a catalog, tap Edit and tick “Sync catalog”."))
		end
		if not (server.sync or server.mirror) then
			return showInfo(_("This catalog is not set to sync.\n\nLong-press it, tap Edit and tick “Sync catalog”."))
		end
		servers_to_sync[1] = server
	else
		for _, server in ipairs(browser.servers or {}) do
			if server.sync or server.mirror then servers_to_sync[#servers_to_sync + 1] = server end
		end
		if #servers_to_sync == 0 then
			return showInfo(_("No catalogs are set to sync.\n\nLong-press a catalog, tap Edit and tick “Sync catalog”."))
		end
	end
	browser.sync, browser.mirror_results, browser.sync_report = true, {}, nil
	browser.sync_server_list = {}
	local info = InfoMessage:new { text = _("Synchronizing lists…") }
	UIManager:show(info)
	UIManager:forceRePaint()
	Sync.pruneTracking(browser)
	local ok, err = pcall(function()
		for _, server in ipairs(servers_to_sync) do Sync.fillPendingSyncs(browser, server) end
	end)
	Sync.prunePendingSyncs(browser)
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
		local done_ok, done_err = pcall(Sync.finalizeCollections, browser)
		if not done_ok then logger.err("OPDS Sync: could not update collections:", done_err) end
		Sync.showSyncSummary(browser)
	end
end

local function queuePending(browser, file, url, source, entry, metadata_source)
	browser.pending_syncs[#browser.pending_syncs + 1] = {
		file = file, url = url, username = browser.root_catalog_username, password = browser.root_catalog_password,
		catalog = source.url, info = Entry.getDescription(metadata_source), metadata = Entry.getMetadata(metadata_source),
	}
end

function Sync.fillPendingSyncs(browser, server)
	browser.root_catalog_password = server.password
	browser.root_catalog_username, browser.root_catalog_title = server.username, server.title
	browser.root_catalog_url, browser.sync_server = server.url, server
	browser.sync_server_list = browser.sync_server_list or {}
	browser.sync_server_list[server.url] = true
	if server.mirror then
		Sync.fillMirrorPendingSyncs(browser, server)
		return
	end
	local tracked = {}
	local new_last_download = nil
	for i, entry in ipairs(Sync.getSyncDownloadList(browser) or {}) do
		local item = entry
		if entry.url then
			local sub_table = Sync.getSyncDownloadList(browser, entry.url) or {}
			if #sub_table > 0 then item = sub_table[2] or sub_table[1] end
		end
		for j, link in ipairs(item.acquisitions) do
			if i == 1 and j == 1 then new_last_download = link.href end
			local filetype = Downloads.getFiletype(link)
			if filetype then
				local file = browser:getLocalDownloadPath(browser:getFileName(entry), filetype)
				queuePending(browser, file, link.href, server, entry, item)
				tracked[#tracked + 1] = { identity = Tracking.identity(item, Tracking.firstAcquisition(item) or link) or file, file = file }
				break
			end
		end
	end
	local sync_dir = browser.settings and browser.settings.sync_dir
	if sync_dir and #tracked > 0 then
		local manifest = Tracking.load(sync_dir)
		local changed = Tracking.track(manifest, sync_dir, server.url, tracked)
		if changed > 0 and not Tracking.save(sync_dir, manifest) then
			logger.warn("OPDS Sync: could not save tracking manifest")
		end
	end
	if new_last_download then
		logger.dbg("Updating opds last download for server", server.title, "to", new_last_download)
		browser:updateFieldInCatalog(server, "last_download", new_last_download)
	end
end

function Sync.fillMirrorPendingSyncs(browser, server)
	local sync_dir = browser.settings.sync_dir
	browser.mirror_results = browser.mirror_results or {}
	local desired_map, order, complete = Mirror.enumerate(browser, server.url)
	local full, desired, desired_paths = {}, {}, {}
	for _, identity in ipairs(order) do
		local d = desired_map[identity]
		local filetype = Downloads.getFiletype(d.link)
		if filetype then
			local target = browser:getLocalDownloadPath(browser:getFileName(d.entry), filetype)
			full[identity] = { entry = d.entry, link = d.link, file = target }
			desired[identity] = true
			desired_paths[Tracking.resolve(sync_dir, target) or target] = true
		end
	end
	local manifest = Tracking.load(sync_dir)
	local catalog = manifest.catalogs and manifest.catalogs[server.url]
	if complete and server.collection and type(catalog) == "table"
		and (next(desired) ~= nil or next(catalog) == nil) then
		local collection_removals = {}
		for id, tracked in pairs(catalog) do
			if not desired[id] then
				local path = Tracking.resolve(sync_dir, type(tracked) == "table" and tracked.file or nil)
				if path and not trackedBySameCollection(manifest, sync_dir, server, path, browser.servers) then
					collection_removals[#collection_removals + 1] = path
				end
			end
		end
		if #collection_removals > 0 then Collections.removeFiles(server.title, collection_removals) end
	end
	local function keepFile(path)
		return desired_paths[path] == true
			or Tracking.isTrackedByOther(manifest, sync_dir, server.url, path)
			or Collections.inOtherCollection(path, server.collection and server.title or nil)
	end
	local result = complete and Mirror.reconcile(sync_dir, manifest, server.url, desired, keepFile)
		or { deleted = {}, detached = {}, failed = {}, skipped = "incomplete" }
	local tracked = {}
	for _, identity in ipairs(order) do
		local d = full[identity]
		if d then tracked[#tracked + 1] = { identity = identity, file = d.file } end
	end
	local changed = Tracking.track(manifest, sync_dir, server.url, tracked)
	if (complete or changed > 0) and not Tracking.save(sync_dir, manifest) then
		logger.warn("OPDS Sync: could not save tracking manifest")
	end
	for _, identity in ipairs(order) do
		local d = full[identity]
		if d then
			local attr = lfs.attributes(d.file)
			local exists = attr and attr.mode == "file" and attr.size > 0
			if not exists then queuePending(browser, d.file, d.link.href, server, d.entry, d.entry) end
		end
	end
	browser.mirror_results[server.url] = {
		deleted = result.deleted or {}, detached = result.detached or {},
		failed = result.failed or {}, skipped = result.skipped,
	}
end

local function isOpdsEntry(entry)
	local entry_url = entry and entry.url
	return type(entry_url) == "string" and entry_url:sub(-5) == ".opds"
end

function Sync.getSyncDownloadList(browser, url_arg)
	local sync_table = {}
	local fetch_url = url_arg or browser.sync_server.url
	local last_download = browser.sync_server.last_download
	local seen = { [fetch_url] = true }
	while true do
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
		if not next_href or seen[next_href] then break end
		seen[next_href] = true
		fetch_url = next_href
	end
	return sync_table
end

function Sync.downloadPendingSyncs(browser)
	Downloads.downloadPendingSyncs(browser, browser.pending_syncs)
	local ok, err = pcall(Sync.finalizeCollections, browser)
	if not ok then logger.err("OPDS Sync: could not update collections:", err) end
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

-- Forget tracking for catalogs no longer configured; the books stay on disk.
function Sync.pruneTracking(browser)
	local sync_dir = browser.settings and browser.settings.sync_dir
	if not sync_dir or lfs.attributes(sync_dir, "mode") ~= "directory" then return end
	local active_urls = {}
	for _, server in ipairs(browser.servers or {}) do active_urls[server.url] = true end
	local manifest = Tracking.load(sync_dir)
	local removed = Tracking.prune(manifest, active_urls)
	if #removed > 0 then
		logger.info("OPDS Sync: forgetting tracking for", table.concat(removed, ", "))
		if not Tracking.save(sync_dir, manifest) then
			logger.warn("OPDS Sync: could not save tracking manifest")
		end
	end
end

function Sync.finalizeCollections(browser)
	local sync_dir = browser.settings and browser.settings.sync_dir
	if not sync_dir or lfs.attributes(sync_dir, "mode") ~= "directory" then return end
	local manifest = Tracking.load(sync_dir)
	for _, server in ipairs(browser.servers or {}) do
		if server.collection then
			local files = {}
			for _, path in ipairs(Tracking.files(manifest, sync_dir, server.url)) do
				local attr = lfs.attributes(path)
				if attr and attr.mode == "file" and attr.size > 0 then files[#files + 1] = path end
			end
			if #files > 0 then Collections.addFiles(server.title, files) end
		end
	end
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
	local removed, detached, undeletable, skipped = 0, 0, 0, {}
	for _, result in pairs(results or {}) do
		if type(result) == "table" then
			removed = removed + #(result.deleted or {}) + #(result.detached or {})
			detached = detached + #(result.detached or {})
			undeletable = undeletable + #(result.failed or {})
			if result.skipped then skipped[result.skipped] = true end
		end
	end
	section(_("Removed"), removed)
	section(_("Not downloaded"), report and report.failed and #report.failed or 0)
	local duplicates = report and report.duplicates or {}
	section(_("Already on the device"), #duplicates)
	if detached > 0 then
		add(T(N_("Mirror sync: %1 book kept for another catalog or collection.", "Mirror sync: %1 books kept for another catalog or collection.", detached), detached))
	end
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
