-- Catalog entry helpers: titles, authors, series, details, streaming and metadata.
local util = require("util")
local logger = require("logger")
local socket_url = require("socket.url")
local _ = require("gettext")
local UriTemplate = require("lib.uri_template")
local RequestHeaders = require("lib.headers")
local Entry = {}

local UNKNOWN_TITLE = "Unknown"
local SERIES_LINE_LIMIT = 3

local function trimmed(text)
	if type(text) ~= "string" then return nil end
	text = util.trim(text)
	return text ~= "" and text or nil
end

local function elementText(value)
	return trimmed(type(value) == "table" and value.name or value)
end

function Entry.hasText(value)
	return type(value) == "string" and value:find("%S") ~= nil
end

function Entry.parseEntryTitle(entry_title, default)
	if type(entry_title) == "string" then return entry_title end
	if type(entry_title) == "table" and type(entry_title.type) == "string"
		and type(entry_title.div) == "string" and entry_title.div ~= "" then
		return entry_title.div
	end
	return default or UNKNOWN_TITLE
end

local function parseAuthorName(entry_author, default)
	local name = type(entry_author) == "table" and entry_author.name
	if type(name) == "table" then return #name > 0 and table.concat(name, ", ") or nil end
	if type(name) == "string" then return name end
	return name ~= nil and name ~= false and default or nil
end

function Entry.parseEntryAuthor(entry_author, default)
	default = default or "Unknown Author"
	local list = type(entry_author) == "table" and entry_author.name == nil and #entry_author > 0
		and entry_author or { entry_author }
	local names = {}
	for _, author in ipairs(list) do
		local name = parseAuthorName(author, default)
		if name then names[#names + 1] = name end
	end
	return #names > 0 and table.concat(names, ", ") or nil
end

function Entry.formatDate(value)
	local text = trimmed(value)
	return text and (text:match("^(%d%d%d%d%-%d%d%-%d%d)[T ]") or text) or nil
end

function Entry.parseEntryDetails(entry)
	local publisher = elementText(entry["dcterms:publisher"])
		or elementText(entry["dc:publisher"]) or elementText(entry.publisher)
	local issued = elementText(entry["dcterms:issued"]) or elementText(entry["dc:issued"])
	local language = elementText(entry["dcterms:language"]) or elementText(entry["dc:language"])
	return publisher, Entry.formatDate(issued), language
end

local function seriesFromElements(entry)
	local name = trimmed(entry["dc:series"])
	if not name then return nil, nil end
	return name, entry["dc:series_index"] or entry["dc:seriesPosition"]
end

local function seriesFromMeta(metas)
	if type(metas) ~= "table" then return nil end
	for _, meta in ipairs(metas) do
		local name = type(meta) == "table" and meta.property == "belongs-to-collection"
			and trimmed(meta["#text"])
		if name then
			if meta.id then
				for _, candidate in ipairs(metas) do
					if type(candidate) == "table" and candidate.property == "group-position"
						and type(candidate.refines) == "string"
						and candidate.refines:gsub("^#", "") == meta.id then
						return name, candidate["#text"]
					end
				end
			end
			return name
		end
	end
end

local function seriesFromContent(markup)
	if type(markup) ~= "string" then return nil end
	local lines_read, metadata_prefix = 0, true
	for line_start, line, after_break in (markup .. "<br />"):gmatch("()(.-)<br%s*/?>()") do
		lines_read = lines_read + 1
		if lines_read > SERIES_LINE_LIMIT then break end
		local wrapper = line:match("^%s*<div[^>]*>") or ""
		local text = line:sub(#wrapper + 1)
		local first, last, value = text:find("^%s*SERIES:([^<]*)")
		local series = trimmed(value)
		if series and first and last then
			local name, index = series:match("^(.-)%s*%[(%d[%d%.]*)%]$")
			if name then name = trimmed(name) else name = series end
			local tail = text:sub(last + 1)
			local normal_prefix = metadata_prefix and name and not series:find("[\r\n]")
				and (not index or tonumber(index))
				and not tail:gsub("</[%w:_%-]+%s*>", ""):find("%S")
			if not normal_prefix then return name, index end
			return name, index,
				line_start + #wrapper + first - 1,
				tail == "" and math.min(after_break - 1, #markup) or line_start + #wrapper + last - 1
		end
		local field = trimmed(text)
		if field and (field:find("[\r\n]") or (not field:match("^RATING:") and not field:match("^TAGS:"))) then
			metadata_prefix = false
		end
	end
end

local function normalizeSeriesIndex(index)
	index = trimmed(index)
	if index and index:match("^%d+%.%d*$") then
		return (index:gsub("0+$", ""):gsub("%.$", ""))
	end
	return index
end

function Entry.parseEntrySeries(entry)
	local name, index = seriesFromElements(entry)
	if not name then name, index = seriesFromMeta(entry.meta) end
	if not name then name, index = seriesFromContent(entry.content) end
	if not name then name, index = seriesFromContent(entry.summary) end
	if name then return name, normalizeSeriesIndex(index) end
end

function Entry.pageNumber(value)
	if type(value) ~= "number" and type(value) ~= "string" then return nil end
	local number = tonumber(value)
	if number and number >= 1 and number <= 9007199254740991 and number % 1 == 0 then
		return number
	end
end

function Entry.parseKavitaStream(remote_url)
	local parsed = type(remote_url) == "string" and socket_url.parse(remote_url)
	if not parsed or not parsed.host or (parsed.scheme ~= "http" and parsed.scheme ~= "https") then
		return nil
	end
	local prefix, api_key = (parsed.path or ""):match("^(.-)/api/opds/([^/]+)/image$")
	if not prefix then return nil end
	local decoded_key = socket_url.unescape(api_key)
	if not RequestHeaders.validate("Authentication", decoded_key) then
		return nil, "Invalid Kavita API key"
	end
	local chapter = parsed.query and ("&" .. parsed.query):match("&chapterId=([^&]+)")
	if not chapter or not chapter:match("^%d+$") or not Entry.pageNumber(chapter) then
		return nil, "Invalid Kavita chapter identity"
	end
	return {
		base = socket_url.build { scheme = parsed.scheme, authority = parsed.authority, path = prefix },
		api_key = UriTemplate.expand("{key}", { key = decoded_key }),
		chapter = chapter,
	}
end

function Entry.extractPSEStreamInfo(link, stream_url)
	local count, last_read, raw
	for key, value in pairs(link) do
		local suffix = type(key) == "string" and key:match(":(%a+)$")
		if suffix == "count" then
			count = Entry.pageNumber(value)
			if not count then logger.warn("OPDS Sync invalid PSE page count") end
		elseif suffix == "lastRead" then
			raw = tonumber(value)
			last_read = Entry.pageNumber(value)
			if not last_read and raw ~= 0 then logger.warn("OPDS Sync invalid PSE resume position") end
		end
	end
	if not count then return nil end
	if last_read and last_read > count then
		logger.warn("OPDS Sync PSE resume position exceeds page count")
		last_read = count
	end
	if Entry.parseKavitaStream(stream_url or link.href) then
		if raw == 0 then
			last_read = 1
		elseif last_read and last_read < count then
			last_read = last_read + 1
		end
	end
	return count, last_read
end

function Entry.getDescription(entry)
	if type(entry.content) ~= "string" then return "" end
	local content = entry.content
	local name, index, first, last = seriesFromContent(content)
	if name and first and last and type(entry.series) == "string"
		and util.htmlEntitiesToUtf8(name) == util.htmlEntitiesToUtf8(entry.series)
		and normalizeSeriesIndex(index) == normalizeSeriesIndex(entry.series_index) then
		content = content:sub(1, first - 1) .. content:sub(last + 1)
	end
	return util.htmlToPlainTextIfHtml(content)
end

function Entry.getMetadata(entry)
	if type(entry) ~= "table" then return {} end
	local metadata = {}
	local values = {
		title = entry.title ~= _(UNKNOWN_TITLE) and entry.title or nil,
		authors = entry.author, series = entry.series, language = entry.language,
	}
	for key, value in pairs(values) do
		if type(value) == "number" then
			metadata[key] = value
		elseif type(value) == "string" and util.trim(value) ~= "" then
			metadata[key] = util.trim(value)
		end
	end
	local index = trimmed(entry.series_index ~= nil and tostring(entry.series_index) or nil)
	if index then metadata.series_index = tonumber(index) or index end
	local description = Entry.getDescription(entry)
	if description:find("%S") then metadata.description = description end
	return metadata
end

function Entry.selectCover(item, context, title, debug_callback)
	local is_book = #item.acquisitions > 0
	if not (item.thumbnail or item.image) or not (is_book or (item.url ~= nil and context.navigation_thumbnails)) then
		return
	end
	if debug_callback then
		debug_callback(is_book and "Book entry with cover:" or "Catalog entry with cover:", title)
	end
	item.cover_url = (context.prefer_large_covers and item.image) or item.thumbnail or item.image
	item.lazy_load_cover = true
end

function Entry.getSearchTemplate(href, context, debug_callback)
	return require("feed.fetch").getSearchTemplate(
		href, context.search_template_type, context.username, context.password,
		debug_callback, context.fetch_state, context.basic_auth_origin or false
	)
end

return Entry
