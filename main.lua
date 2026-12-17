local BD = require("ui/bidi")
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local Dispatcher = require("dispatcher")
local NetworkMgr = require("ui/network/manager")
local OPDSBrowser = require("ui.browser")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local util = require("util")
local _ = require("gettext")
local T = require("ffi/util").template
local Covers = require("covers")
local Settings = require("settings")
local SettingsMenu = require("ui.settings_menu")

local OPDS = WidgetContainer:extend {
	name = "opdssync",
	opds_settings_file = DataStorage:getSettingsDir() .. "/opdssync.lua",
}

local function copyTable(value)
	local result = {}
	for key, item in pairs(value) do
		result[key] = type(item) == "table" and copyTable(item) or item
	end
	return result
end

function OPDS:init()
	local manager = Settings:new(self.opds_settings_file)
	self.settings_manager, self.opds_settings, self.settings = manager, manager.storage, manager.data
	manager:initializeDefaults()
	self.updated = manager.is_first_run or nil
	-- Raw catalog and pending-sync keys share the flat settings table so edits flush with it.
	local defaults = { servers = {}, pending_syncs = {} }
	for key, default in pairs(defaults) do
		local value = self.opds_settings:readSetting(key)
		if value == nil then
			value = copyTable(default)
		end
		self[key], self.settings[key] = value, value
	end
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
		text = _("OPDS Sync Catalog"),
		sorting_hint = "search",
		sub_item_table = SettingsMenu.create(self),
	}
end

function OPDS:onShowOPDSSyncCatalog()
	self.opds_browser = self:_createBrowserInstance()
	UIManager:show(self.opds_browser)
end

function OPDS:onStartOPDSSync()
	NetworkMgr:runWhenConnected(function()
		local browser = self:_createBrowserInstance()
		browser.sync_force = false
		browser:checkSyncDownload()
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
	self.settings_manager:delete()
	Covers.purgeCache()
	self.updated = nil
end

return OPDS
