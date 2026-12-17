-- Validates update archive entry names and kinds before extraction; libarchive only checks the destination.
local Archive = {}

local MAX_ENTRIES = 2000
local MAX_TOTAL_SIZE = 64 * 1024 * 1024
local MAX_PATH_LENGTH = 1024
local MAX_COMPONENT_LENGTH = 255
local MAX_DEPTH = 16

function Archive.entryPath(name, prefix)
	if type(name) ~= "string" or name == "" then return nil, "empty entry name" end
	if #name > MAX_PATH_LENGTH then return nil, "entry name too long" end
	if name:find("%z") or name:find("%c") then return nil, "control character in entry name" end
	if name:find("\\", 1, true) then return nil, "backslash in entry name: " .. name end
	if name:sub(1, 1) == "/" then return nil, "absolute entry name: " .. name end
	local components = {}
	for component in (name:gsub("/$", "") .. "/"):gmatch("([^/]*)/") do
		if component == "" or component == "." or component == ".." then return nil, "unsafe entry name: " .. name end
		if #component > MAX_COMPONENT_LENGTH then return nil, "entry name too long" end
		components[#components + 1] = component
	end
	if #components > MAX_DEPTH then return nil, "entry nested too deep: " .. name end
	if components[1] ~= prefix then return nil, "entry outside " .. tostring(prefix) .. "/: " .. name end
	return table.concat(components, "/", 2)
end

function Archive.validate(entries, prefix, limits)
	limits = limits or {}
	if type(entries) ~= "table" or #entries == 0 then return nil, "empty archive" end
	if #entries > (limits.max_entries or MAX_ENTRIES) then return nil, "too many entries in archive" end
	local checked, seen = {}, {}
	local total, has_file = 0, false
	for __, entry in ipairs(entries) do
		if entry.mode ~= "file" and entry.mode ~= "directory" then
			return nil, "not a file or folder: " .. tostring(entry.path) .. " (" .. tostring(entry.mode) .. ")"
		end
		local rel, err = Archive.entryPath(entry.path, prefix)
		if not rel then return nil, err end
		if entry.mode == "file" and rel == "" then return nil, "top-level entry is a file: " .. entry.path end
		local key = rel:lower()
		if seen[key] and (seen[key] ~= entry.mode or entry.mode == "file") then
			return nil, "duplicate entry: " .. entry.path
		end
		seen[key] = entry.mode
		local size = 0
		if entry.mode == "file" then
			size = tonumber(entry.size) or -1
			if size < 0 then return nil, "bad size for " .. entry.path end
			has_file = true
			total = total + size
			if total > (limits.max_total_size or MAX_TOTAL_SIZE) then return nil, "archive too large when extracted" end
		end
		checked[#checked + 1] = { path = entry.path, rel = rel, mode = entry.mode, size = size }
	end
	for key in pairs(seen) do
		local parent = key:match("^(.*)/[^/]*$")
		while parent do
			if seen[parent] == "file" then return nil, "file used as a folder: " .. parent end
			parent = parent:match("^(.*)/[^/]*$")
		end
	end
	if not has_file then return nil, "no files in archive" end
	return checked, total
end

return Archive
