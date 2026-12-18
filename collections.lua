local lfs = require("libs/libkoreader-lfs")
local Collections = {}

local function validName(name)
	return type(name) == "string" and name:match("%S") ~= nil
end

local function getReadCollection()
	local ok, rc = pcall(require, "readcollection")
	if ok and type(rc) == "table" then return rc end
end

function Collections.addFiles(name, files)
	if not validName(name) or type(files) ~= "table" then return false end
	local rc = getReadCollection()
	if not rc or type(rc.coll) ~= "table" then return false end
	local map = {}
	for _, file in ipairs(files) do
		if type(file) == "string" and lfs.attributes(file, "mode") == "file" then
			map[file] = true
		end
	end
	if next(map) == nil then return false end
	if not rc.coll[name] then
		if type(rc.addCollection) ~= "function" then return false end
		rc:addCollection(name)
	end
	if type(rc.addItemsMultiple) ~= "function" then return false end
	local added = rc:addItemsMultiple(map, { [name] = true })
	if not added or added <= 0 then return false end
	if type(rc.write) ~= "function" then return false end
	rc:write({ [name] = true })
	return true
end

function Collections.removeFiles(name, paths)
	if not validName(name) or type(paths) ~= "table" then return false end
	local rc = getReadCollection()
	if not rc or type(rc.coll) ~= "table" or not rc.coll[name] then return false end
	if type(rc.removeItem) ~= "function" then return false end
	local removed = false
	for _, path in ipairs(paths) do
		if type(path) == "string" and rc:removeItem(path, name, true) then removed = true end
	end
	if not removed then return false end
	if type(rc.write) ~= "function" then return false end
	rc:write({ [name] = true })
	return true
end

function Collections.inOtherCollection(path, exclude_name)
	if type(path) ~= "string" or path == "" then return false end
	local rc = getReadCollection()
	if not rc or type(rc.coll) ~= "table" or type(rc.getCollectionsWithFile) ~= "function" then return true end
	local ok, collections = pcall(rc.getCollectionsWithFile, rc, path)
	if not ok or type(collections) ~= "table" then return true end
	for name in pairs(collections) do
		if name ~= exclude_name then return true end
	end
	return false
end

return Collections
