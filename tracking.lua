-- Per-catalog book tracking stored in the sync folder manifest.
local logger = require("logger")
local lfs = require("libs/libkoreader-lfs")
local Tracking = {
	MANIFEST_NAME = ".opds_sync_mirror.lua",
	MANIFEST_VERSION = 1,
}

function Tracking.normalizeDir(sync_dir)
	local stripped = type(sync_dir) == "string" and sync_dir:gsub("/+$", "") or ""
	return stripped ~= "" and stripped or "/"
end

function Tracking.manifestPath(sync_dir)
	local dir = Tracking.normalizeDir(sync_dir)
	return (dir == "/" and "" or dir) .. "/" .. Tracking.MANIFEST_NAME
end

-- LuaSettings-compatible wrapper ({ data = manifest }) as a deterministic Lua literal.
local function serialize(value)
	if type(value) == "string" then return string.format("%q", value) end
	if type(value) ~= "table" then return tostring(value) end
	local keys = {}
	for key in pairs(value) do keys[#keys + 1] = key end
	table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
	local parts = {}
	for _, key in ipairs(keys) do parts[#parts + 1] = "[" .. serialize(key) .. "]=" .. serialize(value[key]) end
	return "{" .. table.concat(parts, ",") .. "}"
end

local function readOne(path)
	local chunk = loadfile(path)
	if not chunk then return nil end
	setfenv(chunk, {})
	local ok, data = pcall(chunk)
	if not ok or type(data) ~= "table" then return nil end
	if type(data.catalogs) ~= "table" then data = data.data end
	return type(data) == "table" and type(data.catalogs) == "table" and data or nil
end

function Tracking.load(sync_dir)
	local path = Tracking.manifestPath(sync_dir)
	local data = readOne(path) or readOne(path .. ".old")
	local symlink = lfs.symlinkattributes
	if not data and symlink and (symlink(path, "mode") or symlink(path .. ".old", "mode")) then logger.warn("OPDS Sync: ignoring corrupt tracking manifest", path) end
	data = data or { catalogs = {} }
	data.version = Tracking.MANIFEST_VERSION
	return data
end

function Tracking.save(sync_dir, manifest)
	local path = Tracking.manifestPath(sync_dir)
	local tmp = path .. ".tmp"
	local ok = pcall(function()
		local mode = lfs.symlinkattributes(path, "mode")
		if mode == "directory" then error("manifest path is a directory") end
		local file = assert(io.open(tmp, "wb"))
		assert(file:write("-- OPDS Sync tracking manifest\nreturn " .. serialize({ data = manifest }) .. "\n"))
		assert(file:close())
		if mode == "file" then pcall(os.rename, path, path .. ".old") end
		assert(os.rename(tmp, path))
	end)
	if not ok then pcall(os.remove, tmp) end
	return ok
end

function Tracking.identity(entry, link)
	local id = type(entry) == "table" and entry.id
	if type(id) == "string" and id ~= "" then return id end
	return type(link) == "table" and type(link.href) == "string" and link.href ~= "" and link.href or nil
end

function Tracking.firstAcquisition(entry)
	if type(entry) ~= "table" or type(entry.acquisitions) ~= "table" then return nil end
	for _, link in ipairs(entry.acquisitions) do
		if type(link) == "table" and type(link.href) == "string" and link.href ~= "" then return link end
	end
end

function Tracking.resolve(sync_dir, stored)
	if type(stored) ~= "string" or stored == "" then return nil end
	local dir = Tracking.normalizeDir(sync_dir)
	local resolved = stored:sub(1, 1) == "/" and stored or ((dir == "/" and "/" or dir .. "/") .. stored)
	local parts = {}
	for component in resolved:gmatch("[^/]+") do
		if component == ".." then return nil end
		if component ~= "." then parts[#parts + 1] = component end
	end
	local normalized = (resolved:sub(1, 1) == "/" and "/" or "") .. table.concat(parts, "/")
	local inside
	if dir == "/" then
		inside = normalized ~= "/" and normalized:sub(1, 1) == "/"
	else
		inside = normalized:sub(1, #dir + 1) == dir .. "/"
	end
	return normalized, inside
end

function Tracking.track(manifest, sync_dir, catalog_url, items)
	if type(manifest) ~= "table" or type(catalog_url) ~= "string" or catalog_url == "" or type(items) ~= "table" then return 0 end
	local dir = Tracking.normalizeDir(sync_dir)
	local prefix = dir == "/" and "/" or dir .. "/"
	if type(manifest.catalogs) ~= "table" then manifest.catalogs = {} end
	if type(manifest.catalogs[catalog_url]) ~= "table" then manifest.catalogs[catalog_url] = {} end
	local catalog = manifest.catalogs[catalog_url]
	local changed = 0
	for _, item in ipairs(items) do
		local id = type(item) == "table" and item.identity
		local path, inside = Tracking.resolve(dir, type(item) == "table" and item.file or nil)
		if type(id) == "string" and id ~= "" and path then
			local stored = inside and path:sub(1, #prefix) == prefix and path:sub(#prefix + 1) or path
			local existing = catalog[id]
			local old = type(existing) == "table" and existing.file or nil
			if old ~= stored then
				catalog[id] = { file = stored }
				changed = changed + 1
			end
		end
	end
	return changed
end

function Tracking.files(manifest, sync_dir, catalog_url)
	local paths = {}
	if type(manifest) ~= "table" or type(manifest.catalogs) ~= "table" then return paths end
	local catalog = manifest.catalogs[catalog_url]
	if type(catalog) ~= "table" then return paths end
	local seen = {}
	for _, entry in pairs(catalog) do
		local path = Tracking.resolve(sync_dir, type(entry) == "table" and entry.file or nil)
		if path and not seen[path] then
			seen[path] = true
			paths[#paths + 1] = path
		end
	end
	table.sort(paths)
	return paths
end

function Tracking.isTrackedByOther(manifest, sync_dir, catalog_url, path)
	if type(manifest) ~= "table" or type(manifest.catalogs) ~= "table" then return false end
	local target = Tracking.resolve(sync_dir, path)
	if not target then return false end
	for url, catalog in pairs(manifest.catalogs) do
		if url ~= catalog_url and type(catalog) == "table" then
			for _, entry in pairs(catalog) do
				if Tracking.resolve(sync_dir, type(entry) == "table" and entry.file or nil) == target then return true end
			end
		end
	end
	return false
end

function Tracking.prune(manifest, active_urls)
	local removed = {}
	if type(manifest) ~= "table" or type(manifest.catalogs) ~= "table" or type(active_urls) ~= "table" then return removed end
	for url in pairs(manifest.catalogs) do
		if active_urls[url] == nil then removed[#removed + 1] = url end
	end
	for _, url in ipairs(removed) do manifest.catalogs[url] = nil end
	table.sort(removed)
	return removed
end

function Tracking.update(sync_dir, catalog_url, items)
	local manifest = Tracking.load(sync_dir)
	local changed = Tracking.track(manifest, sync_dir, catalog_url, items)
	return changed == 0 or Tracking.save(sync_dir, manifest)
end

function Tracking.recordDownload(sync_dir, catalog_url, identity, file)
	if type(sync_dir) ~= "string" or sync_dir == "" or lfs.attributes(sync_dir, "mode") ~= "directory" then return false end
	if type(catalog_url) ~= "string" or catalog_url == "" then return false end
	if type(identity) ~= "string" or identity == "" then return false end
	if not Tracking.resolve(sync_dir, file) then return false end
	return Tracking.update(sync_dir, catalog_url, { { identity = identity, file = file } })
end

return Tracking
