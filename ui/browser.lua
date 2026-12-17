local Device = require("device")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local T = require("ffi/util").template
local OPDSCoverMenu = require("ui.menus")
local MenuBuilder = require("ui.menu_builder")
local DownloadDialogs = require("ui.download_dialogs")
local Catalog = require("catalog")
local Fetch = require("feed.fetch")
local Loader = require("feed.loader")
local Headers = require("lib.headers")
local Downloads = require("downloads")

local ICON_MENU, ICON_PLUS = "appbar.menu", "plus"
local CATALOG_TYPE, SEARCH_TYPE = "application/atom%+xml", "application/opensearchdescription%+xml"
local SEARCH_TEMPLATE_TYPE, ACQUISITION_REL = "application/atom%+xml", "^http://opds%-spec%.org/acquisition"
local BORROW_REL, STREAM_REL, FACET_REL = "http://opds-spec.org/acquisition/borrow", "http://vaemendis.net/opds-pse/stream", "http://opds-spec.org/facet"
local CATALOG_REL = {
	subsection = true, ["http://opds-spec.org/subsection"] = true, ["http://opds-spec.org/crawlable"] = true,
	["http://opds-spec.org/sort/popular"] = true, ["http://opds-spec.org/sort/new"] = true,
}
local IMAGE_REL = { ["http://opds-spec.org/image"] = true, ["http://opds-spec.org/cover"] = true, ["x-stanza-cover-image"] = true }
local THUMBNAIL_REL = {
	["http://opds-spec.org/image/thumbnail"] = true, ["http://opds-spec.org/thumbnail"] = true, ["x-stanza-cover-image-thumbnail"] = true,
}
local MAPPER_FIELDS = {
	"catalog_type", "search_type", "search_template_type", "acquisition_rel", "borrow_rel",
	"stream_rel", "facet_rel", "catalog_rel", "image_rel", "thumbnail_rel",
}
local function originFor(browser) return Headers.originKey(browser.root_catalog_url) or false end
local function mapperContext(browser)
	local settings = browser.settings or {}
	local context = {
		sync = browser.sync, fetch_state = browser.fetch_state, basic_auth_origin = originFor(browser),
		prefer_large_covers = settings.prefer_large_covers == true, navigation_thumbnails = settings.navigation_thumbnails ~= false,
		username = browser.root_catalog_username, password = browser.root_catalog_password,
	}
	for __, key in ipairs(MAPPER_FIELDS) do context[key] = browser[key] end
	return context
end
local function setRootCatalog(browser, root)
	browser.root_catalog_title = root.text
	for __, key in ipairs({ "url", "username", "password", "raw_names", "stream_sync" }) do browser["root_catalog_" .. key] = root[key] end
end
local function showKeyboard(dialog)
	UIManager:show(dialog)
	dialog:onShowKeyboard()
end
local function applyCatalog(menu_table, facets, search, item_url, browser, paths_updated)
	if #menu_table == 0 and not facets and not search then return false end
	browser.facet_groups, browser.search_url = facets, search
	if not paths_updated then table.insert(browser.paths, { url = item_url, title = browser.catalog_title }) end
	browser:switchItemTable(browser.catalog_title, menu_table)
	local icon, tap = ICON_PLUS, function() browser:addSubCatalog(item_url) end
	if facets or search then
		icon, tap = ICON_MENU, function() browser:showFacetMenu() end
	elseif MenuBuilder.hasCovers(menu_table) then
		icon, tap = ICON_MENU, function() browser:showCatalogMenu() end
	end
	browser.title_bar_left_icon, browser.onLeftButtonTap = icon, tap
	if browser.setTitleBarLeftIcon then browser:setTitleBarLeftIcon(icon) end
	if browser.page_num <= 1 then browser:onNextPage(true) end
	return true
end
local function appendItems(items, browser, itemnumber)
	if #items == 0 then return false end
	for i = 1, #items do browser.item_table[#browser.item_table + 1] = items[i] end
	browser.item_table.hrefs = items.hrefs
	browser:switchItemTable(browser.catalog_title, browser.item_table, itemnumber or -1)
	return true
end
local OPDSBrowser = OPDSCoverMenu:extend {
	title_shrink_font_to_fit = true, catalog_type = CATALOG_TYPE, search_type = SEARCH_TYPE,
	search_template_type = SEARCH_TEMPLATE_TYPE, acquisition_rel = ACQUISITION_REL, borrow_rel = BORROW_REL,
	stream_rel = STREAM_REL, facet_rel = FACET_REL, catalog_rel = CATALOG_REL, image_rel = IMAGE_REL,
	thumbnail_rel = THUMBNAIL_REL, root_catalog_title = nil, root_catalog_username = nil, root_catalog_password = nil, facet_groups = nil,
}
function OPDSBrowser:init()
	self:cancelCatalogLoad()
	require("net.http").setCatalogs(self.servers)
	self.item_table = Catalog.rootItems(self.servers, self.downloads)
	self.catalog_title, self.title_bar_left_icon, self.title_bar_right_icon, self.facet_groups = nil, ICON_MENU, nil, nil
	self.onLeftButtonTap = function() self:showOPDSMenu() end
	OPDSCoverMenu.init(self)
	if Device:hasKeys() then self.key_events.Back, self.key_events.Close = { { Device.input.group.Back } }, { { "Home" } } end
end
function OPDSBrowser:onBack() return (self.paths and #self.paths > 0) and self:onReturn() or self:onClose() end
function OPDSBrowser:_debugLog(...)
	if self.settings and self.settings.debug_mode then require("logger").dbg("OPDS Sync", "Browser:", ...) end
end
function OPDSBrowser:markDirty()
	if self._manager then self._manager.updated = true end
end
function OPDSBrowser:getSetting(key) return self.settings and self.settings[key] end
function OPDSBrowser:saveSetting(key, value)
	if self.settings then self.settings[key] = value end
	if self._manager and self._manager.saveSetting then
		self._manager:saveSetting(key, value)
	elseif self._manager and self._manager.opds_settings then
		self._manager.opds_settings:saveSetting(key, value)
		self._manager.opds_settings:flush()
	end
	self:markDirty()
end
function OPDSBrowser:getDisplayMode() return (self.settings and self.settings.display_mode) or "list" end
function OPDSBrowser:toggleViewMode()
	self:cancelCatalogLoad()
	local current = self:getDisplayMode()
	local new_mode = current == "list" and "grid" or "list"
	self:saveSetting("display_mode", new_mode)
	self:_debugLog("Toggling view mode from", current, "to", new_mode)
	UIManager:show(require("ui/widget/infomessage"):new { text = T(_("Switched to %1"), new_mode == "grid" and _("Grid View") or _("List View")), timeout = 1 })
	local itemnumber = self:getFocusedItemNumber()
	self:switchItemTable(self.catalog_title, self.item_table, itemnumber)
	local page = self:getPageNumber(itemnumber)
	local select_number = itemnumber - ((page - 1) * self.perpage)
	if page ~= self.page or select_number ~= 1 then
		self.page = page
		self:updateItems(select_number)
	end
end
function OPDSBrowser:getFocusedItemNumber()
	local selected, first = self.selected, ((self.page or 1) - 1) * (self.perpage or 0) + 1
	if not Device:hasDPad() or not selected or not self.perpage then return first end
	local columns = (self.layout and self.layout[1]) and #self.layout[1] or 1
	return ((self.page - 1) * self.perpage) + ((selected.y - 1) * columns) + selected.x
end
function OPDSBrowser:showOPDSMenu() UIManager:show(MenuBuilder.buildOPDSMenu(self)) end
function OPDSBrowser:showFacetMenu() UIManager:show(MenuBuilder.buildFacetMenu(self, self.paths[#self.paths].url, MenuBuilder.hasCovers(self.item_table))) end
function OPDSBrowser:showCatalogMenu() UIManager:show(MenuBuilder.buildCatalogMenu(self, self.paths[#self.paths].url, MenuBuilder.hasCovers(self.item_table))) end
function OPDSBrowser:addEditCatalog(item) showKeyboard(MenuBuilder.buildCatalogEditDialog(self, item)) end
function OPDSBrowser:addSubCatalog(item_url) showKeyboard(MenuBuilder.buildSubCatalogDialog(self, item_url)) end
function OPDSBrowser:editCatalogFromInput(fields, item, no_refresh)
	local _, itemnumber, should_refresh = Catalog.edit(self.servers, self.item_table, fields, item, no_refresh)
	if should_refresh then self:switchItemTable(nil, self.item_table, itemnumber) end
	self:markDirty()
end
function OPDSBrowser:deleteCatalog(item)
	self.item_table = Catalog.delete(self.servers, self.item_table, item)
	self:switchItemTable(nil, self.item_table, -1)
	self:markDirty()
end
function OPDSBrowser:getServerFileName(item_url, filetype) return Fetch.getServerFileName(item_url, filetype, self.root_catalog_username, self.root_catalog_password, originFor(self)) end
function OPDSBrowser:genItemTableFromURL(item_url)
	local packet = Loader.prepare(item_url, mapperContext(self))
	if packet.state then Fetch.applyRequestState(packet.state) end
	return packet.items or {}
end
function OPDSBrowser:cancelCatalogLoad()
	self._catalog_generation = (self._catalog_generation or 0) + 1
	local job = self._catalog_job
	self._catalog_job = nil
	if job and job.worker then job.worker:cancel() end
end
function OPDSBrowser:onCloseWidget()
	self:cancelCatalogLoad()
	return OPDSCoverMenu.onCloseWidget(self)
end
function OPDSBrowser:loadCatalog(item_url, context, callback)
	self:cancelCatalogLoad()
	require("cover_loader").stopPrefetch(self)
	local job = {}
	self._catalog_job = job
	job.worker = Loader.start(item_url, context, function(packet, cancelled)
		if self._catalog_job ~= job then return end
		self._catalog_job = nil
		callback(packet, cancelled)
	end)
	return true
end
function OPDSBrowser:updateCatalog(item_url, paths_updated, options)
	options = options or {}
	local context = options.context or mapperContext(self)
	return self:loadCatalog(item_url, context, function(packet)
		if not packet or packet.error or (#packet.items == 0 and not packet.facets and not packet.search) then return end
		if options.paths then self.paths = options.paths end
		if options.root then setRootCatalog(self, options.root) end
		self.catalog_title = options.title or self.catalog_title
		applyCatalog(packet.items, packet.facets, packet.search, item_url, self, paths_updated)
	end)
end
function OPDSBrowser:appendCatalog(item_url, done)
	return self:loadCatalog(item_url, mapperContext(self), function(packet, cancelled)
		local appended = packet and not packet.error and packet.items and appendItems(packet.items, self, self:getFocusedItemNumber())
		if done then done(appended == true, cancelled) end
	end)
end
function OPDSBrowser:searchCatalog(item_url) showKeyboard(MenuBuilder.buildSearchDialog(self, item_url)) end
function OPDSBrowser:showDownloads(item)
	local filename = self:getFileName(item)
	local function createTitle(path, file) return T(_("Download folder:\n%1\n\nDownload filename:\n%2\n\nDownload file type:"), require("ui/bidi").dirpath(path), file or _("<server filename>")) end
	self.download_dialog = DownloadDialogs.buildDownloadDialog(self, item, filename, createTitle)
	UIManager:show(self.download_dialog)
end
function OPDSBrowser:getLocalDownloadPath(filename, filetype, remote_url) return Downloads.localPath(self, filename, filetype, remote_url) end
function OPDSBrowser:onMenuSelect(item)
	self:cancelCatalogLoad()
	local acquisitions = item.acquisitions
	for i = acquisitions and #acquisitions or 0, 1, -1 do
		if acquisitions[i].href and not acquisitions[i].type then table.remove(acquisitions, i) end
	end
	if acquisitions and acquisitions[1] then
		UIManager:show(require("ui.book_info").build(self, item))
	elseif #self.paths == 0 and item.idx == 1 then
		if #self.downloads > 0 then self:showDownloadList() end
		return true
	else
		self:openCatalog(item)
	end
	return true
end
function OPDSBrowser:openCatalog(item)
	if item.authentication then
		return self:loadCatalog(item.authentication.url, { authentication = item.authentication }, function() end)
	end
	self:cancelCatalogLoad()
	local generation, root = self._catalog_generation, #self.paths == 0
	local context = mapperContext(self)
	if root then
		context.username, context.password = item.username, item.password
		context.basic_auth_origin = Headers.originKey(item.url) or false
	end
	NetworkMgr:runWhenConnected(function()
		if self._catalog_generation ~= generation then return end
		if item.searchable then
			if root then setRootCatalog(self, item) end
			self:searchCatalog(item.url)
		else
			self:updateCatalog(item.url, false, { context = context, title = item.text or self.catalog_title or self.root_catalog_title, root = root and item or nil })
		end
	end)
end
function OPDSBrowser:openDefaultCatalog()
	local server = #self.paths == 0 and Catalog.findDefault(self.servers)
	if server then self:openCatalog(Catalog.buildRootEntry(server)) end
end
function OPDSBrowser:onMenuHold(item)
	if #self.paths > 0 or item.idx == 1 then return true end
	local dialog
	local function closeThen(action)
		return function()
			UIManager:close(dialog)
			action()
		end
	end
	local function sync(force)
		return closeThen(function()
			NetworkMgr:runWhenConnected(function()
				self.sync_force = force
				self:checkSyncDownload(item.idx)
			end)
		end)
	end
	dialog = require("ui/widget/buttondialog"):new {
		title = item.text, title_align = "center",
		buttons = {
			{ { text = _("Force sync"), callback = sync(true) }, { text = _("Sync"), callback = sync(false) } },
			{},
			{
				{ text = _("Delete"), callback = function()
					UIManager:show(require("ui/widget/confirmbox"):new {
						text = _("Delete OPDS catalog?"), ok_text = _("Delete"), ok_callback = closeThen(function() self:deleteCatalog(item) end),
					})
				end },
				{ text = _("Edit"), callback = closeThen(function() self:addEditCatalog(item) end) },
			},
		},
	}
	UIManager:show(dialog)
	return true
end
function OPDSBrowser:onReturn()
	if self._catalog_job then
		self:cancelCatalogLoad()
		return true
	end
	local path = self.paths[#self.paths - 1]
	if path then
		local paths = {}
		for index = 1, #self.paths - 1 do paths[index] = self.paths[index] end
		self:updateCatalog(path.url, true, { paths = paths, title = path.title })
	else
		self:init()
	end
	return true
end
function OPDSBrowser:onHoldReturn()
	self:init()
	return true
end
function OPDSBrowser:fetchAhead(page, done)
	page = page or self.page
	local hrefs = self.item_table.hrefs
	if page + 2 <= self.page_num or not hrefs or not hrefs.next then
		if done then done(true) end
		return
	end
	self:appendCatalog(hrefs.next, function(appended, cancelled)
		if appended then
			self:fetchAhead(page, done)
		elseif done then
			done(not cancelled)
		end
	end)
end
function OPDSBrowser:onNextPage(fill_only)
	self:cancelCatalogLoad()
	self:fetchAhead(nil, function(proceed)
		if proceed and not fill_only then OPDSCoverMenu.onNextPage(self) end
	end)
	return true
end
function OPDSBrowser:onGotoPage(page)
	self:cancelCatalogLoad()
	if page >= self.page_num then
		self:fetchAhead(page, function(proceed)
			if proceed then OPDSCoverMenu.onGotoPage(self, page) end
		end)
		return true
	end
	return OPDSCoverMenu.onGotoPage(self, page)
end
function OPDSBrowser:showDownloadList()
	self.download_list = require("ui/widget/menu"):new {
		covers_fullscreen = true, is_borderless = true, is_popout = false, title_bar_fm_style = true,
		onMenuSelect = self.showDownloadListItemDialog, _manager = self, title_bar_left_icon = "appbar.menu", onLeftButtonTap = self.showDownloadListMenu,
	}
	self.download_list.close_callback = function()
		UIManager:close(self.download_list)
		self.download_list = nil
		if self.download_list_updated then
			self.download_list_updated = nil
			self.item_table[1].mandatory = #self.downloads
			self:updateItems(1, true)
		end
	end
	self:updateDownloadListItemTable()
	UIManager:show(self.download_list)
end
function OPDSBrowser:showDownloadListMenu() UIManager:show(DownloadDialogs.buildDownloadListMenu(self)) end
function OPDSBrowser:updateDownloadListItemTable(item_table)
	if not item_table then
		item_table = {}
		for i, item in ipairs(self.downloads) do item_table[i] = { text = item.file:gsub(".*/", ""), mandatory = item.catalog } end
	end
	if self.download_list then self.download_list:switchItemTable(T(_("Downloads (%1)"), #item_table), item_table) end
end
function OPDSBrowser:confirmDownloadDownloadList() UIManager:show(DownloadDialogs.buildDownloadAllConfirmation(self)) end
function OPDSBrowser:confirmClearDownloadList() UIManager:show(DownloadDialogs.buildClearQueueConfirmation(self)) end
function OPDSBrowser:showDownloadListItemDialog(item) return DownloadDialogs.buildDownloadListItemDialog(self, item) end
function OPDSBrowser:setMaxSyncDownload() require("sync").showMaxSyncDialog(self) end
function OPDSBrowser:setSyncDir() require("sync").showSyncDirChooser(self) end
function OPDSBrowser:setSyncFiletypes() require("sync").showFiletypesDialog(self) end
function OPDSBrowser:getFileName(item)
	local original = require("util").replaceAllInvalidChars(item.author and (item.author .. " - " .. item.title) or item.title)
	return (not self.root_catalog_raw_names) and original or nil, original
end
function OPDSBrowser:updateFieldInCatalog(item, name, value)
	Catalog.updateField(item, name, value)
	self:markDirty()
end
function OPDSBrowser:checkSyncDownload(idx) require("sync").checkAndStartSync(self, idx) end
return OPDSBrowser
