local BD = require("ui/bidi")
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local Dispatcher = require("dispatcher")
local NetworkMgr = require("ui/network/manager")
local OPDSBrowser = require("ui.browser")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local util = require("util")
local _ = require("gettext")
local T = require("ffi/util").template
local Covers = require("covers")
local Settings = require("settings")
local SettingsMenu = require("ui.settings_menu")
local UpdateDialog = require("update_ui")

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
	-- Raw catalog, queue and pending-sync keys share the flat settings table so edits flush with it.
	local defaults = { servers = Settings.DEFAULT_SERVERS, downloads = {}, pending_syncs = {} }
	for key, default in pairs(defaults) do
		local value = self.opds_settings:readSetting(key)
		if value == nil then
			value = copyTable(default)
		end
		self[key], self.settings[key] = value, value
	end
	self:onDispatcherRegisterActions()
	self.ui.menu:registerToMainMenu(self)
	local ok, err = pcall(UpdateDialog.cleanupLeftovers, self)
	if not ok then logger.warn("OPDS Sync OTA: cleanup raised", err) end
end

function OPDS:getCoverHeightRatio()
	return self.settings.cover_height_ratio or Settings.DEFAULTS.cover_height_ratio
end

function OPDS:setCoverHeightRatio(ratio, preset_name)
	self.settings.cover_height_ratio = ratio
	self.settings.cover_size_preset = preset_name or "Custom"
	self.opds_settings:flush()
end

function OPDS:getCurrentPresetName()
	return self.settings.cover_size_preset or "Regular"
end

function OPDS:saveSetting(key, value)
	self.settings[key] = value
	self.opds_settings:flush()
end

function OPDS:getSetting(key)
	return self.settings[key]
end

function OPDS:getAvailableFonts()
	local fonts = {
		{ name = "Default UI (Noto Sans)", value = "smallinfofont" },
		{ name = "Alternative UI", value = "infofont" },
	}
	local seen, extensions = {}, { ttf = true, otf = true, ttc = true }
	local function scan(dir, nested)
		local ok, iter, state = pcall(lfs.dir, dir)
		if not ok then return end
		for entry in iter, state do
			local path = dir .. "/" .. entry
			local mode = entry ~= "." and entry ~= ".." and lfs.attributes(path, "mode")
			if mode == "directory" and not nested then
				scan(path, true)
			elseif mode == "file" then
				local base, ext = entry:match("^(.+)%.([^.]+)$")
				if base and extensions[ext:lower()] and not seen[base] then
					seen[base] = true
					fonts[#fonts + 1] = { name = base:gsub("[-_]", " "), value = base }
				end
			end
		end
	end
	scan("./fonts", false)
	scan(DataStorage:getDataDir() .. "/fonts", false)
	table.sort(fonts, function(a, b)
		return a.name < b.name
	end)
	return fonts
end

function OPDS:onDispatcherRegisterActions()
	local actions = {
		opdssync_show_catalog = { event = "ShowOPDSSyncCatalog", title = _("OPDS Sync Catalog") },
		opdssync_sync_all = { event = "StartOPDSSyncAllCatalogs", title = _("OPDS Sync: Sync all catalogs") },
		opdssync_force_sync_all = { event = "StartOPDSForceSyncAllCatalogs", title = _("OPDS Sync: Force sync all catalogs") },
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
		downloads = self.downloads,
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
				if browser.download_list then
					browser.download_list.close_callback()
				end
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

function OPDS:_startSyncFromDispatcher(force_sync)
	if UpdateDialog.restartGate() then return end
	NetworkMgr:runWhenConnected(function()
		-- Syncing overwrites browser credentials, so use a separate hidden browser and never self.opds_browser.
		local browser = self:_createBrowserInstance()
		browser.sync_force = force_sync
		browser:checkSyncDownload()
	end)
end

function OPDS:onStartOPDSSyncAllCatalogs()
	self:_startSyncFromDispatcher(false)
end

function OPDS:onStartOPDSForceSyncAllCatalogs()
	self:_startSyncFromDispatcher(true)
end

function OPDS:addToMainMenu(menu_items)
	if self.ui.document then return end
	menu_items.opdssync = {
		text = _("OPDS Sync Catalog"),
		sorting_hint = "search",
		sub_item_table = SettingsMenu.create(self),
	}
end

for name, handler in pairs(SettingsMenu) do
	if name ~= "create" then
		OPDS[name] = function(self, ...)
			return handler(self, ...)
		end
	end
end

function OPDS:onShowOPDSSyncCatalog()
	if UpdateDialog.restartGate() then return end
	self.opds_browser = self:_createBrowserInstance()
	UIManager:show(self.opds_browser)
	self.opds_browser:openDefaultCatalog()
	UpdateDialog.scheduleAutoCheck(self)
end

function OPDS:showFileDownloadedDialog(file)
	self.last_downloaded_file = file
	UIManager:show(ConfirmBox:new {
		text = T(_("File saved to:\n%1\nWould you like to read the downloaded book now?"), BD.filepath(file)),
		ok_text = _("Read now"),
		ok_callback = function()
			self.last_downloaded_file = nil
			if self.opds_browser then
				self.opds_browser.close_callback()
			end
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

function OPDS:onSuspend()
	UpdateDialog.cancelCheck()
end

OPDS.onCloseWidget = OPDS.onSuspend

-- Called by KOReader's plugin manager for "Delete plugin and settings"; files may already be gone, downloads stay.
function OPDS:deletePluginSettings()
	UpdateDialog.cancelCheck()
	self.settings_manager:delete()
	Covers.purgeCache()
	self.updated = nil
end

return OPDS
