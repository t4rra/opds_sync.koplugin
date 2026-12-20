local Device = require("device")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local OPDSCoverMenu = require("ui.menus")
local MenuBuilder = require("ui.menu_builder")
local Catalog = require("catalog")
local Loader = require("feed.loader")
local UIUtils = require("ui.utils")

local ICON_MENU, ICON_PLUS = "appbar.menu", "plus"
local function showKeyboard(dialog)
	UIManager:show(dialog)
	dialog:onShowKeyboard()
end
local function applyCatalog(menu_table, item_url, browser, paths_updated)
	if #menu_table == 0 then return false end
	if not paths_updated then table.insert(browser.paths, { url = item_url, title = browser.catalog_title }) end
	browser:switchItemTable(browser.catalog_title, menu_table)
	local icon, tap = ICON_PLUS, function() browser:addSubCatalog(item_url) end
	if MenuBuilder.hasCovers(menu_table) then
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
local OPDSBrowser = OPDSCoverMenu:extend { title_shrink_font_to_fit = true }
function OPDSBrowser:init()
	self:cancelCatalogLoad()
	self.item_table = Catalog.rootItems(self.servers)
	self.catalog_title, self.title_bar_left_icon, self.title_bar_right_icon = nil, ICON_MENU, nil
	self.onLeftButtonTap = function() self:showOPDSMenu() end
	self.session = nil
	OPDSCoverMenu.init(self)
	if Device:hasKeys() then self.key_events.Back, self.key_events.Close = { { Device.input.group.Back } }, { { "Home" } } end
end
function OPDSBrowser:onBack() return (self.paths and #self.paths > 0) and self:onReturn() or self:onClose() end
function OPDSBrowser:markDirty()
	if self._manager then self._manager.updated = true end
end
function OPDSBrowser:getFocusedItemNumber()
	local selected, first = self.selected, ((self.page or 1) - 1) * (self.perpage or 0) + 1
	if not Device:hasDPad() or not selected or not self.perpage then return first end
	local columns = (self.layout and self.layout[1]) and #self.layout[1] or 1
	return ((self.page - 1) * self.perpage) + ((selected.y - 1) * columns) + selected.x
end
function OPDSBrowser:showOPDSMenu() UIManager:show(MenuBuilder.buildOPDSMenu(self)) end
function OPDSBrowser:showCatalogMenu() UIManager:show(MenuBuilder.buildCatalogMenu(self, self.paths[#self.paths].url)) end
function OPDSBrowser:addEditCatalog(item) showKeyboard(MenuBuilder.buildCatalogEditDialog(self, item)) end
function OPDSBrowser:addSubCatalog(item_url) showKeyboard(MenuBuilder.buildSubCatalogDialog(self, item_url)) end
function OPDSBrowser:editCatalogFromInput(input, item, no_refresh)
	local itemnumber, should_refresh = Catalog.edit(self.servers, self.item_table, input, item, no_refresh)
	if should_refresh then self:switchItemTable(nil, self.item_table, itemnumber) end
	self:markDirty()
end
function OPDSBrowser:deleteCatalog(item)
	self.item_table = Catalog.delete(self.servers, self.item_table, item)
	self:switchItemTable(nil, self.item_table, -1)
	self:markDirty()
end
function OPDSBrowser:genItemTableFromURL(item_url, context)
	return Loader.loadItems(item_url, context or Catalog.context(self.session))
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
	local context = options.context or Catalog.context(self.session)
	return self:loadCatalog(item_url, context, function(packet)
		if not packet or packet.error or #packet.items == 0 then return end
		if options.paths then self.paths = options.paths end
		if options.root then self.session = Catalog.session(options.root) end
		self.catalog_title = options.title or self.catalog_title
		applyCatalog(packet.items, item_url, self, paths_updated)
	end)
end
function OPDSBrowser:appendCatalog(item_url, done)
	return self:loadCatalog(item_url, Catalog.context(self.session), function(packet, cancelled)
		local appended = packet and not packet.error and packet.items and appendItems(packet.items, self, self:getFocusedItemNumber())
		if done then done(appended == true, cancelled) end
	end)
end
function OPDSBrowser:onMenuSelect(item)
	self:cancelCatalogLoad()
	local acquisitions = item.acquisitions
	for i = acquisitions and #acquisitions or 0, 1, -1 do
		if acquisitions[i].href and not acquisitions[i].type then table.remove(acquisitions, i) end
	end
	if acquisitions and acquisitions[1] then
		UIManager:show(require("ui.book_info").build(self, item))
	else
		self:openCatalog(item)
	end
	return true
end
function OPDSBrowser:openCatalog(item)
	self:cancelCatalogLoad()
	local generation, root = self._catalog_generation, #self.paths == 0
	local session = root and Catalog.session(item) or self.session
	local context = Catalog.context(session)
	NetworkMgr:runWhenConnected(function()
		if self._catalog_generation ~= generation then return end
		self:updateCatalog(item.url, false, {
			context = context,
			title = item.text or self.catalog_title or (session and session.title),
			root = root and item or nil,
		})
	end)
end
function OPDSBrowser:onMenuHold(item)
	if #self.paths > 0 then return true end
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
				self:checkSyncDownload(item.idx, force)
			end)
		end)
	end
	dialog = require("ui/widget/buttondialog"):new {
		title = item.text, title_align = "center",
		buttons = {
			{ { text = _("Re-sync all"), callback = sync(true) }, { text = _("Sync"), callback = sync(false) } },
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
function OPDSBrowser:setSyncDir() require("sync").showSyncDirChooser(self) end
function OPDSBrowser:getFileName(item)
	return UIUtils.defaultFilename(item)
end
function OPDSBrowser:checkSyncDownload(idx, force) require("sync").checkAndStartSync(self, idx, force) end
return OPDSBrowser
