-- Atom (OPDS 1.x) feed parser and item mapper.
local util = require("util")
local luxl = require("luxl")
local ffi = require("ffi")
local socket_url = require("socket.url")
local DocumentRegistry = require("document/documentregistry")
local _ = require("gettext")
local UrlUtils = require("lib.url")
local FileUtils = require("lib.file")
local Entry = require("feed.entry")
local Atom = {}

local hasText = Entry.hasText
local ENTITIES = { lt = "<", gt = ">", amp = "&", quot = '"', apos = "'" }

local function unescape(str)
	return (str:gsub("&(#?)([%d%a]+);", function(hash, name)
		if ENTITIES[name] then return ENTITIES[name] end
		local code = hash == "#" and (name:sub(1, 1) == "x" and tonumber(name:sub(2), 16) or tonumber(name))
		return code and util.unicodeCodepointToUtf8(code)
	end))
end

local LIST_ELEMENTS = { entry = true, link = true, Url = true, author = true, meta = true }
local ATTRIBUTES_WITH_TEXT = { meta = true }

local function flatTable(xlex, element, keep_attributes)
	element = element or {}
	local attr_name, has_attributes = nil, false
	for event, offset, size in xlex:Lexemes() do
		local text = ffi.string(xlex.buf + offset, size)
		if event == luxl.EVENT_START and text ~= "xml" then
			local child = flatTable(xlex, nil, ATTRIBUTES_WITH_TEXT[text])
			if LIST_ELEMENTS[text] then
				element[text] = element[text] or {}
				element[text][#element[text] + 1] = child
			elseif type(element) == "table" then
				element[text] = child
			end
		elseif event == luxl.EVENT_ATTR_NAME then
			attr_name = unescape(text)
		elseif event == luxl.EVENT_ATTR_VAL then
			element[attr_name] = unescape(text)
			attr_name, has_attributes = nil, true
		elseif event == luxl.EVENT_TEXT then
			if keep_attributes and has_attributes then element["#text"] = unescape(text)
			else element = unescape(text) end
		elseif event == luxl.EVENT_END then
			return element
		end
	end
	return element
end

function Atom.parse(text)
	text = text:gsub("<%?xml%-stylesheet.-%?>", "")
		:gsub("<!%-%-.-%-%->", "")
		:gsub("<([%l:]+)/>", "<%1 />")
		:gsub("<([bh]r)>", "<%1 />")
		:gsub("<!%[CDATA%[(.-)%]%]>", function(s)
			return (s:gsub("%p", { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;" }))
		end)
		:gsub("<content%s+[^<>]-/>", "<content />")
		:gsub('<content type=".-">', "<content>")
		:gsub("<content>(.-)</content>", function(s)
			local escaped = s:gsub("%p", { ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;", ["'"] = "&apos;" })
			return '<content type="text">' .. escaped .. "</content>"
		end)
	return assert(flatTable(luxl.new(text, #text)))
end

function Atom.map(catalog, item_url, context, debug_callback)
	local items = {}
	if not catalog then return items, nil, nil end
	local feed = catalog.feed or catalog
	local facet_groups, hrefs, search_url, has_opensearch = {}, {}, nil, false
	local function build_href(href)
		return UrlUtils.buildAbsolute(item_url, href)
	end
	for __, link in ipairs(feed.link or {}) do
		if link.type ~= nil then
			if link.type:find(context.catalog_type) and link.rel and link.href then
				hrefs[link.rel] = build_href(link.href)
			end
			if not context.sync then
				if link.type:find(context.search_type) and link.href then
					local template = Entry.getSearchTemplate(build_href(link.href), context, debug_callback)
					if template then
						search_url = build_href(template)
						has_opensearch = true
					end
				end
				if link.type:find(context.search_template_type) and link.rel and link.rel:find("search")
					and link.href and not has_opensearch then
					search_url = build_href(link.href:gsub("{searchTerms}", "%%s"))
				end
				if link.rel == context.facet_rel then
					local group_name = link["opds:facetGroup"] or _("Filters")
					facet_groups[group_name] = facet_groups[group_name] or {}
					facet_groups[group_name][#facet_groups[group_name] + 1] = link
				end
			end
		end
	end
	items.hrefs = hrefs
	for __, entry in ipairs(feed.entry or {}) do
		local acquisitions = {}
		local item = { id = type(entry.id) == "string" and entry.id or nil, acquisitions = acquisitions }
		for ___, link in ipairs(entry.link or {}) do
			local href = build_href(link.href)
			if UrlUtils.isCatalogNavigationLink(link, context.catalog_type, context.catalog_rel) then
				item.url = href
			end
			if link.rel or link.title then
				local before = #acquisitions
				if link.rel == context.borrow_rel then
					acquisitions[#acquisitions + 1] = { type = "borrow" }
				elseif UrlUtils.isAcquisitionLink(link, context.acquisition_rel) then
					acquisitions[#acquisitions + 1] = { type = link.type, href = href, title = link.title }
				elseif link.rel == context.stream_rel then
					local count, last_read = Entry.extractPSEStreamInfo(link, href)
					if count then
						acquisitions[#acquisitions + 1] = {
							type = link.type, href = href, title = link.title, count = count, last_read = last_read,
						}
					end
				elseif context.thumbnail_rel[link.rel] then item.thumbnail = href
				elseif context.image_rel[link.rel] then item.image = href
				elseif link.rel ~= "alternate" and FileUtils.mimeExtension(link.type, DocumentRegistry) then
					acquisitions[#acquisitions + 1] = { type = link.type, href = href, title = link.title }
				end
				if #acquisitions == before and (link.title == "pdf" or link.type == "application/pdf")
					and link.rel ~= "subsection" then
					local parsed = socket_url.parse(link.href) or { path = link.href }
					local path = parsed.path or ""
					if not util.stringEndsWith(path, "/pdf/") and util.getFileNameSuffix(path) ~= "pdf" then
						parsed.path = path == "" and ".pdf" or path .. ".pdf"
						acquisitions[#acquisitions + 1] = {
							type = link.title, href = build_href(socket_url.build(parsed)),
						}
					end
				end
			end
		end
		local title = Entry.parseEntryTitle(entry.title, _("Unknown"))
		local author = Entry.parseEntryAuthor(entry.author, _("Unknown Author"))
		item.text = author and (title .. " - " .. author) or title
		item.series, item.series_index = Entry.parseEntrySeries(entry)
		item.publisher, item.published, item.language = Entry.parseEntryDetails(entry)
		Entry.selectCover(item, context, title, debug_callback)
		item.title, item.author = title, author
		local content = hasText(entry.content) and entry.content or (hasText(entry.summary) and entry.summary)
		if content then item.content = content end
		items[#items + 1] = item
	end
	if next(facet_groups) == nil then facet_groups = nil end
	return items, facet_groups, search_url
end

return Atom
