-- File helpers for book filenames and safe tree removal.
local lfs = require("libs/libkoreader-lfs")
local util = require("util")
local File = {}

local MIME_EXTENSIONS = {
	["application/x-cbr"] = "cbr",
	["application/x-rar"] = "cbr",
	["application/x-rar-compressed"] = "cbr",
	["application/vnd.comicbook+rar"] = "cbr",
	["application/x-cbt"] = "cbt",
	["application/x-cb7"] = "cb7",
}

function File.ensureExtension(filename, filetype, is_known)
	if not filename or not filetype then return filename end
	local suffix = util.getFileNameSuffix(filename)
	if suffix ~= "" and not (is_known and not is_known(suffix)) then return filename end
	return filename .. "." .. filetype:lower()
end

function File.mimeExtension(mimetype, registry)
	local base = type(mimetype) == "string" and mimetype:match("^%s*([^;%s]+)")
	if not base then return nil end
	base = base:lower()
	for __, candidate in ipairs({ mimetype, base }) do
		if registry:hasProvider(nil, candidate) then return registry:mimeToExt(candidate) end
	end
	local extension = MIME_EXTENSIONS[base]
	if extension and registry:hasProvider("dummy." .. extension) then return extension end
end

function File.sanitize(filename, directory)
	return util.getSafeFilename(filename, directory)
end

function File.fixUtf8(filename, replacement)
	return util.fixUtf8(filename, replacement or "_")
end

local function removeEntry(path)
	local mode = lfs.symlinkattributes(path, "mode")
	if mode ~= "directory" then
		if mode == nil then return true end
		return os.remove(path)
	end
	local names = {}
	local ok, iter, state = pcall(lfs.dir, path)
	if not ok then return nil, tostring(iter) end
	for name in iter, state do
		if name ~= "." and name ~= ".." then names[#names + 1] = name end
	end
	local failure
	for __, name in ipairs(names) do
		local removed, err = removeEntry(path .. "/" .. name)
		if not removed then failure = failure or err end
	end
	local removed, err = lfs.rmdir(path)
	if not removed then failure = failure or (path .. ": " .. tostring(err)) end
	return failure == nil and true or nil, failure
end

function File.removeTree(path)
	-- Only absolute clean paths are touched; links are unlinked, never followed.
	if type(path) ~= "string" or path == "" then return nil, "no path to remove" end
	if path:sub(1, 1) ~= "/" then return nil, "not an absolute path: " .. path end
	-- A trailing slash would make the system look through a link to its folder.
	path = path:gsub("/+$", "")
	if path == "" then return nil, "refusing to remove the root folder" end
	if path:find("/%.%.?/") or path:match("/%.%.?$") then return nil, "refusing a path with . or .. in it: " .. path end
	return removeEntry(path)
end

return File
