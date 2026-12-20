local BD = require("ui/bidi")
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local Dispatcher = require("dispatcher")
local NetworkMgr = require("ui/network/manager")
local OPDSBrowser = require("ui.browser")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local LuaSettings = require("luasettings")
local util = require("util")
local _ = require("gettext")
local T = require("ffi/util").template
local UIUtils = require("ui.utils")
local Covers = require("covers")
local Loader = require("feed.loader")
local Sync = require("sync")
local Http = require("net.http")
local V = require("opds_sync_version")

local OPDS = WidgetContainer:extend {
	name = "opdssync",
	opds_settings_file = DataStorage:getSettingsDir() .. "/opdssync.lua",
}

function OPDS:init()
	local storage = LuaSettings:open(self.opds_settings_file)
	storage.data = storage.data or {}
	self.opds_settings, self.settings = storage, storage.data
	self.updated = next(storage.data) == nil or nil
	if self.settings.save_book_description == nil then self.settings.save_book_description = true end
	-- Raw catalog and pending-sync keys share the flat settings table so edits flush with it.
	for _, key in ipairs({ "servers", "pending_syncs" }) do
		local value = self.opds_settings:readSetting(key)
		if value == nil then value = {} end
		self[key], self.settings[key] = value, value
	end
	Http.setCatalogs(self.servers)
	self:onDispatcherRegisterActions()
	self.ui.menu:registerToMainMenu(self)
end

function OPDS:saveSetting(key, value)
	self.settings[key] = value
	self.opds_settings:flush()
end

function OPDS:getSetting(key)
	return self.settings[key]
end

function OPDS:onDispatcherRegisterActions()
	local actions = {
		opdssync_show_catalog = { event = "ShowOPDSSyncCatalog", title = _("OPDS Sync Catalog") },
	}
	for id, action in pairs(actions) do
		action.category = "none"
		action.filemanager = true
		Dispatcher:registerAction(id, action)
	end
end

function OPDS:markDirty()
	self.updated = true
end

function OPDS:getFileName(item)
	return UIUtils.defaultFilename(item)
end

function OPDS:genItemTableFromURL(item_url, context)
	return Loader.loadItems(item_url, context)
end

function OPDS:_createBrowserInstance()
	return OPDSBrowser:new {
		servers = self.servers,
		settings = self.settings,
		pending_syncs = self.pending_syncs,
		title = _("OPDS Sync Catalog"),
		is_popout = false,
		is_borderless = true,
		title_bar_fm_style = true,
		show_covers = true,
		_manager = self,
		file_downloaded_callback = function(file)
			self:showFileDownloadedDialog(file)
		end,
		close_callback = function()
			local browser = self.opds_browser
			if browser then
				UIManager:close(browser)
			end
			self.opds_browser = nil
			local file = self.last_downloaded_file
			if file and self.ui and self.ui.file_chooser then
				self.ui.file_chooser:changeToPath(util.splitFilePathName(file), file)
			end
			self.last_downloaded_file = nil
		end,
	}
end

function OPDS:addToMainMenu(menu_items)
	if self.ui.document then return end
	menu_items.opdssync = {
		text = _("OPDS Sync"),
		sorting_hint = "search",
		sub_item_table = {
			{ text = _("Browse Catalogs"), callback = function() self:onShowOPDSSyncCatalog() end },
			{ text = _("Sync"), callback = function() self:onStartOPDSSync() end },
			{ text = _("Settings"), sub_item_table = {
				{ text = _("Save Metadata with Downloads"),
					checked_func = function() return self:getSetting("save_book_description") ~= false end,
					callback = function()
						local current = self:getSetting("save_book_description") ~= false
						self:saveSetting("save_book_description", not current)
						UIUtils.info(not current and _("Metadata will be saved with downloaded books.") or _("Metadata will no longer be saved with downloaded books."), 2)
					end },
				{ text = T(_("Version: %1"), V.VERSION), enabled = false },
			} },
		},
	}
end

function OPDS:onShowOPDSSyncCatalog()
	self.opds_browser = self:_createBrowserInstance()
	UIManager:show(self.opds_browser)
end

function OPDS:onStartOPDSSync()
	NetworkMgr:runWhenConnected(function()
		Sync.checkAndStartSync(self)
	end)
end

function OPDS:showFileDownloadedDialog(file)
	self.last_downloaded_file = file
	UIManager:show(ConfirmBox:new {
		text = T(_("File saved to:\n%1\nWould you like to read the downloaded book now?"), BD.filepath(file)),
		ok_text = _("Read now"),
		ok_callback = function()
			if self.opds_browser then
				self.opds_browser.close_callback()
			end
			self.last_downloaded_file = nil
			if self.ui.document then
				self.ui:switchDocument(file)
			else
				self.ui:openFile(file)
			end
		end,
	})
end

function OPDS:onFlushSettings()
	if self.updated then
		self.opds_settings:flush()
		self.updated = nil
	end
end

-- Called by KOReader's plugin manager for "Delete plugin and settings"; files may already be gone, downloads stay.
function OPDS:deletePluginSettings()
	local storage = self.opds_settings
	if storage.purge then
		storage:purge()
	else
		os.remove(self.opds_settings_file)
	end
	os.remove(self.opds_settings_file .. ".old")
	storage.file = nil
	Covers.purgeCache()
	self.updated = nil
end

return OPDS
