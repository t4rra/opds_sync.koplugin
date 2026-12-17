local ButtonDialog = require("ui/widget/buttondialog")
local SpinWidget = require("ui/widget/spinwidget")
local UIManager = require("ui/uimanager")
local Catalog = require("catalog")
local Covers = require("covers")
local CoverLoader = require("cover_loader")
local Settings = require("settings")
local UpdateDialog = require("update_ui")
local UIUtils = require("ui.utils")
local _ = require("gettext")
local T = require("ffi/util").template
local Version = require("opds_sync_version")

local SettingsMenu = {}
local function row(text, callback, selected, enabled)
	if selected then text = "✓ " .. text end
	return { { text = text, callback = callback, enabled = enabled ~= false } }
end
local function showDialog(plugin, field, title, rows)
	plugin[field] = ButtonDialog:new { title = title, title_align = "center", buttons = rows }
	UIManager:show(plugin[field])
end
local function switchDialog(plugin, field, open)
	return function()
		UIManager:close(plugin[field])
		open(plugin)
	end
end
local function saveChoices(plugin, updates, text, timeout)
	for key, value in pairs(updates) do plugin:saveSetting(key, value) end
	UIUtils.info(text, timeout)
end
local function choiceDialog(plugin, field, title, options, onChoose, selected, extras, label)
	label = label or function(option) return option.name end
	local rows = {}
	for __, option in ipairs(options) do
		rows[#rows + 1] = row(label(option), function()
			UIManager:close(plugin[field])
			onChoose(option)
		end, selected(option))
		if option.separator then rows[#rows + 1] = {} end
	end
	for __, extra in ipairs(extras or {}) do rows[#rows + 1] = extra end
	showDialog(plugin, field, title, rows)
end
local function spinDialog(plugin, cfg)
	local widget
	local extra_action = cfg.extra_action and function()
		UIManager:close(widget)
		cfg.extra_action(plugin)
	end or nil
	widget = SpinWidget:new { title_text = cfg.title, info_text = cfg.info,
		value = cfg.value ~= nil and cfg.value or plugin:getSetting(cfg.key) or cfg.default,
		value_min = cfg.min, value_max = cfg.max, value_step = cfg.step or 1, value_hold_step = cfg.hold or 1,
		unit = cfg.unit, ok_text = _("Apply"), default_value = cfg.default, callback = cfg.onApply,
		extra_text = cfg.extra_text, extra_callback = extra_action,
	}
	UIManager:show(widget)
	return widget
end
local function saveSpinDialog(plugin, key, cfg)
	cfg.onApply = function(widget)
		plugin:saveSetting(key, widget.value)
		UIUtils.info(type(cfg.message) == "function" and cfg.message(widget.value) or T(cfg.message, widget.value), cfg.timeout or 2)
	end
	cfg.key = key
	spinDialog(plugin, cfg)
end
function SettingsMenu.showCoverSizeMenu(plugin)
	local current_preset, current_ratio = plugin:getCurrentPresetName(), plugin:getCoverHeightRatio()
	local custom = current_preset == "Custom" and ("✓ Custom (" .. math.floor(current_ratio * 100) .. "%)") or _("Custom")
	choiceDialog(plugin, "cover_size_dialog", _("Cover Size Settings\n\nSelect a preset or choose custom size"), Settings.COVER_SIZE_PRESETS,
		function(preset)
			plugin:setCoverHeightRatio(preset.ratio, preset.name)
			UIUtils.info(T(_("Cover size set to %1 (%2%).\n\n%3\n\nChanges will apply when you next browse a catalog."),
				preset.name, math.floor(preset.ratio * 100), preset.description), 3)
		end, function(preset) return current_preset == preset.name end,
		{ {}, row(custom, switchDialog(plugin, "cover_size_dialog", SettingsMenu.showCustomSizeDialog)) },
		function(preset) return preset.name .. " - " .. preset.description end)
end
function SettingsMenu.showCustomSizeDialog(plugin)
	spinDialog(plugin, {
		title = _("Custom Cover Size"),
		info = _("Adjust the size of book covers as a percentage of screen height.\n\n• Smaller values = more books per page\n• Larger values = bigger covers, fewer books per page\n\nRecommended: 8-12% for compact, 15-20% for large"),
		value = math.floor(plugin:getCoverHeightRatio() * 100), min = 5, max = 25, step = 1, hold = 5, unit = "%", default = 10,
		extra_text = _("Back to Presets"), extra_action = function(p) SettingsMenu.showCoverSizeMenu(p) end,
		onApply = function(widget)
			plugin:setCoverHeightRatio(widget.value / 100, "Custom")
			UIUtils.info(T(_("Cover size set to Custom (%1%).\n\nChanges will apply when you next browse a catalog."), widget.value), 3)
		end,
	})
end
function SettingsMenu.showFontSelectionMenu(plugin, setting_key, title)
	local current_font, fonts = plugin:getSetting(setting_key), plugin:getAvailableFonts()
	for i, font in ipairs(fonts) do font.separator = i % 5 == 0 and i < #fonts end
	choiceDialog(plugin, "font_dialog", T(_("%1 Selection\n\nChoose a font"), title), fonts, function(font)
		plugin:saveSetting(setting_key, font.value)
		UIUtils.info(T(_("%1 set to:\n%2\n\nChanges will apply when you next browse a catalog."), title, font.name), 3)
	end, function(font) return current_font == font.value end)
end
function SettingsMenu.showSizeSelectionMenu(plugin, setting_key, title, min_size, max_size, default_size)
	saveSpinDialog(plugin, setting_key, {
		title = title, info = _("Adjust the font size.\n\nChanges will apply when you next browse a catalog."),
		min = min_size, max = max_size, default = default_size, unit = "pt", hold = 2,
		message = function(value) return T(_("%1 set to %2pt.\n\nChanges will apply when you next browse a catalog."), title, value) end,
	})
end
function SettingsMenu.showGridLayoutMenu(plugin)
	local current_columns = plugin.settings.grid_columns or 3
	local current_preset = plugin.settings.grid_size_preset or "Balanced"
	local is_preset = current_preset == "Compact" or current_preset == "Balanced" or current_preset == "Spacious"
	local custom = is_preset and _("Custom") or ("✓ " .. _("Custom") .. " (" .. current_columns .. " " .. _("cols") .. ")")
	choiceDialog(plugin, "grid_layout_dialog", _("Grid Layout Presets\n\nChoose how books are displayed in grid view"), Settings.GRID_PRESETS,
		function(preset)
			saveChoices(plugin, { grid_columns = preset.columns, grid_size_preset = preset.name },
				T(_("Grid layout set to %1\n\n%2\n\nChanges will apply when you next browse a catalog in grid view."), preset.name, preset.desc), 2.5)
		end, function(preset) return current_preset == preset.name and current_columns == preset.columns end,
		{ {}, row(custom, switchDialog(plugin, "grid_layout_dialog", SettingsMenu.showGridColumnsMenu)) },
		function(preset) return preset.name .. " (" .. preset.columns .. " " .. _("cols") .. ")" end)
end
function SettingsMenu.showGridColumnsMenu(plugin)
	local current_columns = plugin.settings.grid_columns or 3
	local options = {}
	for cols = 2, 4 do
		local suffix = cols == 2 and _("columns (wider)") or cols == 3 and _("columns (balanced)") or _("columns (compact)")
		options[#options + 1] = { value = cols, name = tostring(cols) .. " " .. suffix }
	end
	choiceDialog(plugin, "grid_columns_dialog", _("Custom Grid Columns\n\nManually choose column count"), options, function(option)
		saveChoices(plugin, { grid_columns = option.value, grid_size_preset = "Custom" },
			T(_("Grid columns set to %1 (Custom).\n\nChanges will apply when you next browse a catalog in grid mode."), option.value), 2)
	end, function(option) return current_columns == option.value end,
		{ {}, row("← " .. _("Back to Presets"), switchDialog(plugin, "grid_columns_dialog", SettingsMenu.showGridLayoutMenu)) })
end
function SettingsMenu.showGridBorderMenu(plugin)
	local settings = plugin.settings
	local current_style, current_size = settings.grid_border_style or "none", settings.grid_border_size or 2
	local current_color = settings.grid_border_color or "dark_gray"
	local styles = {
		{ id = "none", name = _("No Borders"), desc = _("Clean, borderless grid") },
		{ id = "hash", name = _("Hash Grid"), desc = _("Shared borders like # pattern") },
		{ id = "individual", name = _("Individual Tiles"), desc = _("Each book has its own border") },
	}
	local rows = { row(_("Border Style"), nil, false, false) }
	for __, style in ipairs(styles) do
		rows[#rows + 1] = row(style.name, function()
			UIManager:close(plugin.grid_border_dialog)
			saveChoices(plugin, { grid_border_style = style.id },
				T(_("Border style set to: %1\n\n%2\n\nChanges will apply when you next browse a catalog in grid view."), style.name, style.desc), 2.5)
		end, current_style == style.id)
	end
	rows[#rows + 1] = {}
	if current_style ~= "none" then
		local color_name = current_color == "dark_gray" and _("Dark Gray") or current_color == "light_gray" and _("Light Gray") or _("Black")
		rows[#rows + 1] = row(_("Customize Borders"), nil, false, false)
		rows[#rows + 1] = row(T(_("Border Thickness: %1px"), current_size), switchDialog(plugin, "grid_border_dialog", SettingsMenu.showGridBorderSizeMenu))
		rows[#rows + 1] = row(T(_("Border Color: %1"), color_name), switchDialog(plugin, "grid_border_dialog", SettingsMenu.showGridBorderColorMenu))
	end
	showDialog(plugin, "grid_border_dialog", _("Grid Border Settings\n\nCustomize the appearance of grid borders"), rows)
end
function SettingsMenu.showGridBorderSizeMenu(plugin)
	saveSpinDialog(plugin, "grid_border_size", {
		title = _("Border Thickness"),
		info = _("Adjust the thickness of grid borders.\n\n• Thinner borders = more subtle\n• Thicker borders = more defined\n\nRecommended: 2-3px"),
		min = 1, max = 5, step = 1, hold = 1, unit = "px", default = 2,
		message = _("Border thickness set to %1px.\n\nChanges will apply when you next browse a catalog in grid view."),
		extra_text = _("Back to Borders"), extra_action = function(p) SettingsMenu.showGridBorderMenu(p) end,
	})
end
function SettingsMenu.showGridBorderColorMenu(plugin)
	local current_color = plugin.settings.grid_border_color or "dark_gray"
	local colors = {
		{ id = "light_gray", name = _("Light Gray"), desc = _("Subtle, minimal contrast") },
		{ id = "dark_gray", name = _("Dark Gray"), desc = _("Balanced, clear definition") },
		{ id = "black", name = _("Black"), desc = _("High contrast, bold borders") },
	}
	choiceDialog(plugin, "grid_border_color_dialog", _("Border Color\n\nChoose the color for grid borders"), colors, function(color)
		saveChoices(plugin, { grid_border_color = color.id },
			T(_("Border color set to: %1\n\n%2\n\nChanges will apply when you next browse a catalog in grid view."), color.name, color.desc), 2.5)
	end, function(color) return current_color == color.id end,
		{ {}, row("← " .. _("Back to Border Settings"), switchDialog(plugin, "grid_border_color_dialog", SettingsMenu.showGridBorderMenu)) })
end
function SettingsMenu.showCoverCacheSizeDialog(plugin)
	saveSpinDialog(plugin, "cover_cache_max_mb", {
		title = _("Cover Cache Size"),
		info = _("Set the maximum disk space used for cached cover images.\n\nLarger values improve offline reuse and reduce refetching after browsing."),
		min = 8, max = 1024, step = 8, hold = 32, unit = "MB", default = Settings.DEFAULTS.cover_cache_max_mb,
		message = _("Cover cache size set to %1 MB."),
	})
end
function SettingsMenu.showCoverCacheTTLDialog(plugin)
	saveSpinDialog(plugin, "cover_cache_ttl_minutes", {
		title = _("Cover Cache TTL"),
		info = _("Set how long cached covers remain fresh before revalidation by refetching.\n\nShorter TTL picks up changed covers sooner. Longer TTL reduces network requests."),
		min = 5, max = 10080, step = 5, hold = 60, unit = _("min"), default = Settings.DEFAULTS.cover_cache_ttl_minutes,
		message = _("Cover cache TTL set to %1 minutes."),
	})
end
function SettingsMenu.clearCoverCache()
	Covers.clearCache()
	UIUtils.info(_("Cover cache cleared."), 2)
end
local function is_true(value) return value == true end
local function not_false(value) return value ~= false end
local function stopPrefetch(plugin)
	if plugin.opds_browser then CoverLoader.stopPrefetch(plugin.opds_browser) end
end
local function toggleItem(plugin, key, text, check, on_text, off_text, timeout, after)
	return {
		text = text,
		checked_func = function() return check(plugin:getSetting(key)) end,
		callback = function()
			local current = check(plugin:getSetting(key))
			plugin:saveSetting(key, not current)
			if after then after(plugin) end
			UIUtils.info(not current and on_text or off_text, timeout)
		end,
	}
end
local function choiceItem(text, checked_func, callback)
	return { text = text, checked_func = checked_func, callback = callback }
end
local function buildDefaultCatalogItems(plugin)
	local function choose(server)
		Catalog.setDefault(plugin.servers, server)
		plugin.opds_settings:flush()
		UIUtils.info(server and T(_("%1 will open when you browse catalogs.\n\nPress Back to return to the list of catalogs."), server.title)
			or _("The list of catalogs will be shown when you browse catalogs."), 2)
	end
	local items = {
		{ text = _("None (show the list of catalogs)"), radio = true, separator = true,
			checked_func = function() return Catalog.findDefault(plugin.servers) == nil end, callback = function() choose(nil) end },
	}
	for __, server in ipairs(plugin.servers) do
		items[#items + 1] = { text = server.title, radio = true, callback = function() choose(server) end,
			checked_func = function() return server.is_default == true end }
	end
	return items
end
function SettingsMenu.create(plugin)
	local function menu(text, ...) return { text = text, sub_item_table = { ... } } end
	local function action(text, callback) return { text = text, callback = callback } end
	local function setAndInfo(key, value, message)
		return function()
			plugin:saveSetting(key, value)
			UIUtils.info(message, 2)
		end
	end
	local function modeItem(text, mode, message)
		return choiceItem(text, function()
			local current = plugin.settings.display_mode
			return mode == "list" and (current == "list" or current == nil) or current == mode
		end, setAndInfo("display_mode", mode, message))
	end
	local function colorItem(value, text, message) return choiceItem(text, function() return plugin:getSetting("info_color") == value end, setAndInfo("info_color", value, message)) end
	local function toggle(key, text, check, on_text, off_text, timeout, after) return toggleItem(plugin, key, text, check, on_text, off_text, timeout, after) end
	return {
		action(_("Browse Catalogs"), function() plugin:onShowOPDSSyncCatalog() end),
		action(_("Sync all catalogs"), function() plugin:onStartOPDSSyncAllCatalogs() end),
		menu(_("Settings"),
			{ text_func = function()
				local server = Catalog.findDefault(plugin.servers)
				return server and T(_("Default Catalog: %1"), server.title) or _("Default Catalog")
			end, sub_item_table_func = function() return buildDefaultCatalogItems(plugin) end },
			menu(_("Cover Settings"),
				toggle("prefer_large_covers", _("Prefer Large Covers"), is_true,
					_("High-quality cover source enabled.\n\nChanges apply on next catalog browse."), _("Fast thumbnail cover source enabled.\n\nChanges apply on next catalog browse."), 2),
				toggle("cover_cache_enabled", _("Enable Cover Cache"), not_false,
					_("Cover cache enabled.\n\nPreviously downloaded covers can be reused."), _("Cover cache disabled.\n\nCovers will be fetched from the server each time."), 2, stopPrefetch),
				toggle("cover_parallel_downloads", _("Parallel Cover Downloads"), not_false,
					_("Parallel cover downloads enabled.\n\nSeveral covers are downloaded at once."), _("Parallel cover downloads disabled.\n\nCovers are downloaded one at a time."), 2, stopPrefetch),
				toggle("cover_prefetch_enabled", _("Prefetch Neighboring Covers"), is_true,
					_("Neighboring cover prefetch enabled.\n\nWhile idle in a cover view, cache covers for one neighboring page. Requires Cover Cache and Parallel Cover Downloads."), _("Neighboring cover prefetch disabled."), 3, stopPrefetch),
				toggle("navigation_thumbnails", _("Thumbnails on Navigation Entries"), not_false,
					_("Thumbnails on navigation entries enabled.\n\nChanges apply on next catalog browse."), _("Thumbnails on navigation entries disabled.\n\nChanges apply on next catalog browse."), 2),
				menu(_("Advanced"),
					action(_("Cache Size (MB)"), function() plugin:showCoverCacheSizeDialog() end),
					action(_("Cache TTL (minutes)"), function() plugin:showCoverCacheTTLDialog() end),
					action(_("Clear Cover Cache"), function() plugin:clearCoverCache() end))),
			menu(_("Display Mode"),
				modeItem(_("List View"), "list", _("Display mode set to List View.\n\nChanges will apply when you next browse a catalog.")),
				modeItem(_("Grid View"), "grid", _("Display mode set to Grid View.\n\nChanges will apply when you next browse a catalog."))),
			menu(_("List View Settings"), action(_("Cover Size"), function() plugin:showCoverSizeMenu() end)),
			menu(_("Grid View Settings"),
				action(_("Grid Layout"), function() plugin:showGridLayoutMenu() end),
				action(_("Grid Borders"), function() plugin:showGridBorderMenu() end)),
			menu(_("Font & Text"),
				toggle("use_same_font", _("Use Same Font for All"), is_true,
					_("Now using the same font for title and details.\n\nChanges apply on next catalog browse."), _("Now using separate fonts for title and details.\n\nChanges apply on next catalog browse."), 2),
				menu(_("Title Settings"),
					action(_("Title Font"), function() plugin:showFontSelectionMenu("title_font", _("Title Font")) end),
					action(_("Title Size"), function() plugin:showSizeSelectionMenu("title_size", _("Title Font Size"), 12, 24, 16) end),
					toggle("title_bold", _("Title Bold"), is_true, _("Title is now bold."), _("Title is now regular weight."), 2)),
				menu(_("Information Settings"),
					{ text = _("Info Font"), enabled_func = function() return not plugin:getSetting("use_same_font") end,
						callback = function() plugin:showFontSelectionMenu("info_font", _("Information Font")) end },
					action(_("Info Size"), function() plugin:showSizeSelectionMenu("info_size", _("Information Font Size"), 10, 20, 14) end),
					toggle("info_bold", _("Info Bold"), is_true, _("Information text is now bold."), _("Information text is now regular weight."), 2),
					menu(_("Info Color"),
						colorItem("dark_gray", _("Dark Gray (Subtle)"), _("Information text color set to dark gray.")),
						colorItem("black", _("Black (High Contrast)"), _("Information text color set to black."))))),
			toggle("save_book_description", _("Save Metadata with Downloads"), not_false,
				_("Metadata will be saved with downloaded books."), _("Metadata will no longer be saved with downloaded books."), 2),
			menu(_("Updates"),
				action(_("Check for updates"), function() UpdateDialog.checkNow(plugin) end),
				{ text = _("Automatic update check (weekly)"), checked_func = function() return plugin:getSetting(UpdateDialog.AUTO_CHECK) ~= false end,
					callback = function() plugin:saveSetting(UpdateDialog.AUTO_CHECK, plugin:getSetting(UpdateDialog.AUTO_CHECK) == false) end },
				{ text = _("Roll back to previous version"), enabled_func = function() return UpdateDialog.hasBackup(plugin) end,
					callback = function() UpdateDialog.rollback(plugin) end },
				{ text = _("Allow updating a development install"), checked_func = function() return plugin:getSetting(UpdateDialog.ALLOW_DEV) == true end,
					callback = function()
						local allow = plugin:getSetting(UpdateDialog.ALLOW_DEV) ~= true
						plugin:saveSetting(UpdateDialog.ALLOW_DEV, allow)
						if allow then UIUtils.info(_("Updates will now replace a development install. A linked plugin folder is moved aside as the backup; the folder it points to is not changed.")) end
					end }),
			menu(_("Developer"),
				{ text = _("Debug Mode"), checked_func = function() return plugin.settings.debug_mode == true end,
					callback = function()
						local enabled = not plugin.settings.debug_mode
						plugin:saveSetting("debug_mode", enabled)
						UIUtils.info(enabled and _("Debug mode enabled.\n\nDetailed logging is now active.") or _("Debug mode disabled.\n\nNormal logging restored."), 2)
					end }),
			{ text = T(_("About OPDS Sync v%1"), Version.VERSION),
				callback = function()
					local about = T(_("OPDS Sync Plugin\nVersion: %1\n\nAn enhanced OPDS catalog browser with cover display support.\n\nFeatures:\n• List and Grid view modes\n• Customizable covers and fonts\n• Grid border options\n\nBased on KOReader's OPDS plugin"), Version.VERSION)
					UIUtils.info(about .. "\n\n" .. UpdateDialog.lastCheckedText(plugin), 5)
				end })
	}
end
return SettingsMenu
