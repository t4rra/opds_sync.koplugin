local UIUtils = require("ui.utils")
local _ = require("gettext")

local SettingsMenu = {}
local function toggleItem(plugin, key, text, check, on_text, off_text, timeout)
	return {
		text = text,
		checked_func = function() return check(plugin:getSetting(key)) end,
		callback = function()
			local current = check(plugin:getSetting(key))
			plugin:saveSetting(key, not current)
			UIUtils.info(not current and on_text or off_text, timeout)
		end,
	}
end
local function not_false(value) return value ~= false end
function SettingsMenu.create(plugin)
	return {
		{ text = _("Browse Catalogs"), callback = function() plugin:onShowOPDSSyncCatalog() end },
		{ text = _("Sync"), callback = function() plugin:onStartOPDSSync() end },
		{ text = _("Settings"), sub_item_table = {
			toggleItem(plugin, "save_book_description", _("Save Metadata with Downloads"), not_false,
				_("Metadata will be saved with downloaded books."), _("Metadata will no longer be saved with downloaded books."), 2),
		} },
	}
end
return SettingsMenu
