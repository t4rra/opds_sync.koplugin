-- Minimal subset of KOReader's util.lua used by pure-logic specs.
local bit, lfs = require("bit"), require("lfs")
local band, bor, rshift = bit.band, bit.bor, bit.rshift
local util = {}
function util.trim(s) local from = s:match("^%s*()"); return from > #s and "" or s:match(".*%S", from) end
function util.stringEndsWith(str, ending) return ending == "" or str:sub(-#ending) == ending end
function util.makePath(path)
	if lfs.attributes(path, "mode") == "directory" then return true end
	local components = path:sub(1, 1) == "/" and "/" or ""
	for component in path:gmatch("([^/]+)") do
		components = components .. component .. "/"
		if not lfs.attributes(components, "mode") and not lfs.mkdir(components) then return nil end
	end
	return true
end
function util.replaceAllInvalidChars(str) return str and (str:gsub('[\\/:*?"<>|]', "_"):gsub("[.%s]+$", "")) or nil end
local function replaceSlashChar(str) return str and str:gsub("%/", "_") end
function util.splitFilePathName(file)
	if not file or file == "" then return "", "" end; if not file:find("/") then return "", file end; return file:match("(.*/)(.*)")
end
function util.splitFileNameSuffix(file)
	if not file or file == "" then return "", "" end; if not file:find("%.") then return file, "" end; return file:match("(.*)%.(.*)")
end
function util.getFileNameSuffix(file) return select(2, util.splitFileNameSuffix(file)) end
function util.fixUtf8(str, replacement)
	local pos, len = 1, #str
	while pos <= len do
		if str:find("^[%z\1-\127]", pos) then pos = pos + 1
		elseif str:find("^[\194-\223][\128-\191]", pos) then pos = pos + 2
		elseif str:find("^\224[\160-\191][\128-\191]", pos) or str:find("^[\225-\236][\128-\191][\128-\191]", pos)
			or str:find("^\237[\128-\159][\128-\191]", pos) or str:find("^[\238-\239][\128-\191][\128-\191]", pos) then pos = pos + 3
		elseif str:find("^\240[\144-\191][\128-\191][\128-\191]", pos) or str:find("^[\241-\243][\128-\191][\128-\191][\128-\191]", pos)
			or str:find("^\244[\128-\143][\128-\191][\128-\191]", pos) then pos = pos + 4
		else
			str = str:sub(1, pos - 1) .. replacement .. str:sub(pos + 1); pos = pos + #replacement; len = len + #replacement - 1
		end
	end
	return str
end
function util.unicodeCodepointToUtf8(c)
	if c < 0x80 then return string.char(c) end
	if c < 0x800 then return string.char(bor(0xC0, rshift(c, 6)), bor(0x80, band(c, 0x3F))) end
	if c < 0x10000 then
		if c >= 0xD800 and c <= 0xDFFF then return "\u{FFFD}" end
		return string.char(bor(0xE0, rshift(c, 12)), bor(0x80, band(rshift(c, 6), 0x3F)), bor(0x80, band(c, 0x3F)))
	end
	if c < 0x110000 then
		return string.char(bor(0xF0, rshift(c, 18)), bor(0x80, band(rshift(c, 12), 0x3F)), bor(0x80, band(rshift(c, 6), 0x3F)), bor(0x80, band(c, 0x3F)))
	end
	return "\u{FFFD}"
end
local HTML_ENTITIES = { { "&lt;", "<" }, { "&gt;", ">" }, { "&quot;", '"' }, { "&lsquo;", "\u{2018}" }, { "&rsquo;", "\u{2019}" },
	{ "&ldquo;", "\u{201C}" }, { "&rdquo;", "\u{201D}" }, { "&mdash;", "\u{2014}" }, { "&apos;", "'" }, { "&nbsp;", "\u{00A0}" },
	{ "&#(%d+);", function(x) return util.unicodeCodepointToUtf8(tonumber(x)) end },
	{ "&#x(%x+);", function(x) return util.unicodeCodepointToUtf8(tonumber(x, 16)) end }, { "&amp;", "&" } }
function util.htmlEntitiesToUtf8(text)
	for _, t in ipairs(HTML_ENTITIES) do text = text:gsub(t[1], t[2]) end
	return text
end
function util.htmlToPlainText(text)
	text = text:gsub("%s*<%s*br%s*/?>%s*", "\n"):gsub("%s*</%s*p%s*>%s*", "\n"):gsub("%s*<%s*p%s*/>%s*", "\n"):gsub("%s*<%s*p%s*>%s*", "\n\t"):gsub("<[^>]*>", "")
	return util.htmlEntitiesToUtf8(text):gsub("^[\n%s]*", ""):gsub("[\n%s]*$", "")
end
function util.htmlToPlainTextIfHtml(text)
	local is_html = false; local _, tags = text:gsub("<%w+.->", "")
	if tags > 0 then is_html = true else
		local _, encoded = text:gsub("&lt;%a+&gt;", ""); if encoded > 0 then is_html = true; text = util.htmlEntitiesToUtf8(text) end
	end
	if is_html then return util.htmlToPlainText(text) end; return (text:gsub("]]>%s*$", ""))
end
function util.getSafeFilename(str, path)
	local filename, suffix = util.splitFileNameSuffix(str); local replace = path and path ~= "" and replaceSlashChar or util.replaceAllInvalidChars
	if suffix:len() > 10 then filename, suffix = str, nil end
	filename = util.fixUtf8(util.htmlToPlainTextIfHtml(filename:gsub("\r?\n", " "):gsub("\t", " ")):sub(1, 240), "")
	if suffix and suffix ~= "" then return replace(filename) .. "." .. replace(suffix) end; return replace(filename)
end
function util.urlEncode(url, preserve_chars)
	if url == nil then return nil end
	local pattern = string.format("([^%%w%-%._~%s])", preserve_chars or "")
	return (url:gsub("\n", "\r\n"):gsub(pattern, function(c) return string.format("%%%02X", c:byte()) end))
end
return util
