-- Mirror sync: enumerate a feed and delete tracked files that left it.
local lfs = require("libs/libkoreader-lfs")
local Tracking = require("tracking")
local Mirror = {
	MAX_PAGES = 500,
	MAX_SUBFEED_DEPTH = 2,
}

function Mirror.enumerate(browser, url, context)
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
			local ok, items = pcall(browser.genItemTableFromURL, browser, current, context)
			if not ok or type(items) ~= "table" or #items == 0 then
				complete = false
				return
			end
			for _, entry in ipairs(items) do
				local link = Tracking.firstAcquisition(entry)
				local id = link and Tracking.identity(entry, link)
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

local function reconcileCatalog(dir, manifest, catalog_url, desired, keep_file, result)
	if type(manifest) ~= "table" or type(manifest.catalogs) ~= "table" then return "invalid" end
	local catalog = manifest.catalogs[catalog_url]
	if type(catalog) ~= "table" then return nil end
	if next(desired) == nil and next(catalog) ~= nil then return "empty" end
	for id, entry in pairs(catalog) do
		if not desired[id] then
			local stored = type(entry) == "table" and entry.file or nil
			if type(stored) ~= "string" or stored == "" then
				result.missing = result.missing + 1
				catalog[id] = nil
			else
				local path, inside = Tracking.resolve(dir, stored)
				if not path or not inside then
					result.refused = result.refused + 1
				else
					local attr_ok, mode = pcall(lfs.symlinkattributes, path, "mode")
					if not attr_ok or (mode ~= "file" and mode ~= "link") then
						result.missing = result.missing + 1
						catalog[id] = nil
					else
						local detached = false
						if type(keep_file) == "function" then
							local keep_ok, keep = pcall(keep_file, path)
							detached = (not keep_ok) or (keep and true) or false
						end
						if detached then
							catalog[id] = nil
							result.detached[#result.detached + 1] = path
						else
							local remove_ok, removed = pcall(os.remove, path)
							if remove_ok and removed == true then
								result.deleted[#result.deleted + 1] = path
								catalog[id] = nil
							else
								result.failed[#result.failed + 1] = { file = path }
							end
						end
					end
				end
			end
		end
	end
end

function Mirror.reconcile(sync_dir, manifest, catalog_url, desired, keep_file)
	local result = { deleted = {}, detached = {}, missing = 0, failed = {}, refused = 0 }
	local ok, skipped = pcall(reconcileCatalog, Tracking.normalizeDir(sync_dir), manifest, catalog_url, desired or {}, keep_file, result)
	if ok then result.skipped = skipped else result.skipped = "error" end
	return result
end

return Mirror
