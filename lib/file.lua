-- File helpers for book filenames.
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

return File
