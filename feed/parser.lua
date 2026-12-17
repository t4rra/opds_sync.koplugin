-- Parses Atom (OPDS 1.x) and JSON (OPDS 2.0) feeds; OPDS 2.0 feeds are tagged by format.
local Atom = require("feed.atom")
local Json = require("lib.json")

local Parser = {
	FORMAT_KEY = "_opdssync_format",
	ATOM = "atom",
	OPDS2 = "opds2",
}

local BOM = "\239\187\191"
local PRUNED = { "readingOrder", "resources", "toc", "landmarks", "pageList" }

local function prune(item)
	if type(item) ~= "table" then return end
	for _, key in ipairs(PRUNED) do
		item[key] = nil
	end
end

local function pruneList(list)
	for _, item in ipairs(type(list) == "table" and list or {}) do
		prune(item)
	end
end

function Parser.detectFormat(text, content_type)
	local first = type(text) == "string"
		and (text:sub(1, 3) == BOM and text:sub(4) or text):match("^%s*(.)") or nil
	if first == "{" or first == "[" then return Parser.OPDS2 end
	if first == "<" then return Parser.ATOM end
	if type(content_type) == "string" and content_type:lower():find("json", 1, true) then return Parser.OPDS2 end
	return Parser.ATOM
end

function Parser.parse(text, content_type)
	text = text:sub(1, 3) == BOM and text:sub(4) or text
	if Parser.detectFormat(text, content_type) ~= Parser.OPDS2 then
		return Atom.parse(text)
	end
	local feed, err = Json.decode(text)
	if feed == nil then error("Cannot read the OPDS 2.0 feed: " .. tostring(err), 0) end
	if type(feed) ~= "table" or feed[1] ~= nil then
		error("Cannot read the OPDS 2.0 feed: it is not a JSON object", 0)
	end
	prune(feed)
	pruneList(feed.publications)
	for _, group in ipairs(type(feed.groups) == "table" and feed.groups or {}) do
		if type(group) == "table" then pruneList(group.publications) end
	end
	feed[Parser.FORMAT_KEY] = Parser.OPDS2
	return feed
end

function Parser.isOpds2(feed)
	return type(feed) == "table" and feed[Parser.FORMAT_KEY] == Parser.OPDS2
end

return Parser
