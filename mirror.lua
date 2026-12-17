-- Mirror manifest: tracks downloadable files per catalog and deletes those that left a fully-read feed.
local logger = require("logger")
local lfs = require("libs/libkoreader-lfs")
local Mirror = {
	MANIFEST_NAME = ".opds_sync_mirror.lua",
	MANIFEST_VERSION = 1,
	MAX_PAGES = 500,
	MAX_SUBFEED_DEPTH = 2,
}

function Mirror.normalizeDir(sync_dir)
	local stripped = type(sync_dir) == "string" and sync_dir:gsub("/+$", "") or ""
	return stripped ~= "" and stripped or "/"
end

function Mirror.manifestPath(sync_dir)
	local dir = Mirror.normalizeDir(sync_dir)
	return (dir == "/" and "" or dir) .. "/" .. Mirror.MANIFEST_NAME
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

function Mirror.load(sync_dir)
	local path = Mirror.manifestPath(sync_dir)
	local data = readOne(path) or readOne(path .. ".old")
	local symlink = lfs.symlinkattributes
	if not data and symlink and (symlink(path, "mode") or symlink(path .. ".old", "mode")) then logger.warn("mirror sync: ignoring corrupt manifest", path) end
	data = data or { catalogs = {} }
	data.version = Mirror.MANIFEST_VERSION
	return data
end

function Mirror.save(sync_dir, manifest)
	local path = Mirror.manifestPath(sync_dir)
	local tmp = path .. ".tmp"
	local ok = pcall(function()
		local mode = lfs.symlinkattributes(path, "mode")
		if mode == "directory" then error("manifest path is a directory") end
		local file = assert(io.open(tmp, "wb"))
		assert(file:write("-- OPDS Sync mirror manifest\nreturn " .. serialize({ data = manifest }) .. "\n"))
		assert(file:close())
		if mode == "file" then pcall(os.rename, path, path .. ".old") end
		assert(os.rename(tmp, path))
	end)
	if not ok then pcall(os.remove, tmp) end
	return ok
end

function Mirror.identity(entry, link)
	local id = type(entry) == "table" and entry.id
	if type(id) == "string" and id ~= "" then return id end
	return type(link) == "table" and type(link.href) == "string" and link.href ~= "" and link.href or nil
end

local function firstAcquisition(entry)
	if type(entry.acquisitions) ~= "table" then return nil end
	for _, link in ipairs(entry.acquisitions) do if type(link) == "table" and type(link.href) == "string" and link.href ~= "" then return link end end
end

function Mirror.enumerate(browser, url)
	local desired, order, seen, complete = {}, {}, {}, true
	if type(url) ~= "string" or url == "" then return desired, order, false end
	seen[url] = true
	local function walk(fetch_url, depth)
		local page, current = 0, fetch_url
		while current do
			page = page + 1
			if page > Mirror.MAX_PAGES then
				complete = false
				return
			end
			local ok, items = pcall(browser.genItemTableFromURL, browser, current)
			if not ok or type(items) ~= "table" or #items == 0 then
				complete = false
				return
			end
			for _, entry in ipairs(items) do
				local link = type(entry) == "table" and firstAcquisition(entry)
				local id = link and Mirror.identity(entry, link)
				if id and not desired[id] then
					desired[id] = { entry = entry, link = link }
					order[#order + 1] = id
				elseif not link and type(entry) == "table" and type(entry.url) == "string"
					and entry.url:sub(-5) == ".opds" and depth < Mirror.MAX_SUBFEED_DEPTH and not seen[entry.url] then
					seen[entry.url] = true
					walk(entry.url, depth + 1)
				end
			end
			local next_href = type(items.hrefs) == "table" and items.hrefs.next
			current = type(next_href) == "string" and next_href ~= "" and next_href or nil
		end
	end
	walk(url, 0)
	return desired, order, complete
end

-- Resolve a stored manifest path inside dir, refusing ".." and shared-prefix siblings.
local function deleteTracked(dir, stored)
	if type(stored) ~= "string" or stored == "" then return "missing" end
	local resolved = stored:sub(1, 1) == "/" and stored or ((dir == "/" and "/" or dir .. "/") .. stored)
	local parts = {}
	for component in resolved:gmatch("[^/]+") do
		if component == ".." then return "refused" end
		if component ~= "." then parts[#parts + 1] = component end
	end
	local normalized = (resolved:sub(1, 1) == "/" and "/" or "") .. table.concat(parts, "/")
	local inside = dir == "/" and normalized ~= "/" and normalized:sub(1, 1) == "/"
		or normalized:sub(1, #dir + 1) == dir .. "/"
	if not inside then return "refused" end
	local attr_ok, mode = pcall(lfs.symlinkattributes, normalized, "mode")
	if not attr_ok or (mode ~= "file" and mode ~= "link") then return "missing" end
	local remove_ok, removed = pcall(os.remove, normalized)
	if remove_ok and removed == true then return "deleted", normalized end
	return "failed", normalized
end

local function reconcileCatalog(dir, manifest, catalog_url, desired, result)
	if type(manifest) ~= "table" or type(manifest.catalogs) ~= "table" then return "invalid" end
	local catalog = manifest.catalogs[catalog_url]
	if type(catalog) ~= "table" then return nil end
	if next(desired) == nil and next(catalog) ~= nil then return "empty" end
	for id, entry in pairs(catalog) do
		if not desired[id] then
			local outcome, path = deleteTracked(dir, type(entry) == "table" and entry.file or nil)
			if outcome == "deleted" then result.deleted[#result.deleted + 1] = path
			elseif outcome == "failed" then result.failed[#result.failed + 1] = { file = path }
			elseif outcome == "missing" then result.missing = result.missing + 1
			elseif outcome == "refused" then result.refused = result.refused + 1 end
			if outcome == "deleted" or outcome == "missing" then catalog[id] = nil end
		end
	end
end

function Mirror.reconcile(sync_dir, manifest, catalog_url, desired)
	local result = { deleted = {}, missing = 0, failed = {}, refused = 0 }
	local ok, skipped = pcall(reconcileCatalog, Mirror.normalizeDir(sync_dir), manifest, catalog_url, desired or {}, result)
	if ok then result.skipped = skipped else result.skipped = "error" end
	return result
end

function Mirror.trackDownloads(manifest, sync_dir, catalog_url, items)
	if type(manifest) ~= "table" then return end
	local dir = Mirror.normalizeDir(sync_dir)
	local prefix = dir == "/" and "/" or dir .. "/"
	if type(manifest.catalogs) ~= "table" then manifest.catalogs = {} end
	local catalog = type(manifest.catalogs[catalog_url]) == "table" and manifest.catalogs[catalog_url] or nil
	for _, item in ipairs(items) do
		local id = type(item) == "table" and item.mirror_identity
		local file = type(item) == "table" and item.file
		if type(id) == "string" and id ~= "" and type(file) == "string" and file ~= "" then
			if not catalog then
				catalog = {}
				manifest.catalogs[catalog_url] = catalog
			end
			local relative = file:sub(1, #prefix) == prefix and file:sub(#prefix + 1) or file
			catalog[id] = { file = relative }
		end
	end
end
return Mirror
