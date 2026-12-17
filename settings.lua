-- Flat plugin settings persisted in KOReader's LuaSettings storage.
local LuaSettings = require("luasettings")
local Settings = {}

Settings.DEFAULTS = {
	save_book_description = true,
}

Settings.ICONS = {
	ADD_CATALOG = "\u{f067}",
	DOWNLOAD = "\u{2B07}",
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
	for key, value in pairs(Settings.DEFAULTS) do
		if self.data[key] == nil then self.data[key] = value end
	end
end

return Settings
