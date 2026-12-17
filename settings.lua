-- Flat plugin settings persisted in KOReader's LuaSettings storage.
local LuaSettings = require("luasettings")
local _ = require("gettext")
local Settings = {}

Settings.DEFAULTS = {
	cover_height_ratio = 0.10,
	cover_size_preset = "Regular",
	prefer_large_covers = false,
	cover_cache_enabled = true,
	cover_cache_max_mb = 64,
	cover_cache_ttl_minutes = 720,
	cover_parallel_downloads = true,
	cover_prefetch_enabled = false,
	navigation_thumbnails = true,
	ota_auto_check = true,
	ota_allow_dev = false,
	save_book_description = true,
	display_mode = "list",
	grid_columns = 3,
	grid_cover_height_ratio = 0.20,
	grid_size_preset = "Balanced",
	grid_border_style = "none",
	grid_border_size = 2,
	grid_border_color = "dark_gray",
	debug_mode = false,
	title_font = "smallinfofont",
	title_size = 16,
	title_bold = true,
	use_same_font = true,
	info_font = "smallinfofont",
	info_size = 14,
	info_bold = false,
	info_color = "dark_gray",
}

Settings.DEFAULT_SERVERS = {
	{ title = "Project Gutenberg", url = "https://m.gutenberg.org/ebooks.opds/?format=opds" },
	{ title = "Standard Ebooks", url = "https://standardebooks.org/feeds/opds" },
	{ title = "ManyBooks", url = "http://manybooks.net/opds/index.php" },
	{ title = "Internet Archive", url = "https://bookserver.archive.org/" },
	{ title = "textos.info (Spanish)", url = "https://www.textos.info/catalogo.atom" },
	{ title = "Gallica (French)", url = "https://gallica.bnf.fr/opds" },
}

Settings.COVER_SIZE_PRESETS = {
	{ name = "Compact", description = "8 books per page", ratio = 0.08 },
	{ name = "Regular", description = "6 books per page (default)", ratio = 0.10 },
	{ name = "Large", description = "4 books per page", ratio = 0.15 },
	{ name = "Extra Large", description = "3 books per page", ratio = 0.20 },
}

Settings.GRID_PRESETS = {
	{ name = "Compact", columns = 4, desc = _("More books per page, smaller covers") },
	{ name = "Balanced", columns = 3, desc = _("Good balance of size and quantity") },
	{ name = "Spacious", columns = 2, desc = _("Fewer books, larger covers") },
}

Settings.ICONS = {
	MENU = "appbar.menu",
	PLUS = "plus",
	AUTHENTICATED = "\u{f2c0}",
	SYNC_ENABLED = "\u{f46a}",
	GRID_VIEW = "\u{25A6}",
	LIST_VIEW = "\u{2261}",
	ADD_CATALOG = "\u{f067}",
	SEARCH = "\u{f002}",
	FILTER = "\u{f0b0}",
	DOWNLOAD = "\u{2B07}",
	STREAM_START = "\u{23EE}",
	STREAM_NEXT = "\u{23E9}",
	STREAM_RESUME = "\u{25B6}",
	SERIES = "\u{2756}",
}

function Settings:new(settings_file)
	local o = setmetatable({ settings_file = settings_file }, { __index = self })
	o.storage = LuaSettings:open(o.settings_file)
	o.storage.data = o.storage.data or {}
	o.data = o.storage.data
	o.is_first_run = next(o.data) == nil
	return o
end

function Settings:delete()
	local file, storage = self.settings_file, self.storage
	if storage.purge then
		storage:purge()
	else
		os.remove(file)
	end
	os.remove(file .. ".old")
	storage.file = nil
end

function Settings:initializeDefaults()
	local data = self.data
	if data.prefer_large_covers == nil then
		data.prefer_large_covers = self.storage:readSetting("large_cover") == true
	end
	for key, value in pairs(Settings.DEFAULTS) do
		if data[key] == nil then data[key] = value end
	end
end

return Settings
