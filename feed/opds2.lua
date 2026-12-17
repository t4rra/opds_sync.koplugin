-- OPDS 2.0 mapper: flatten groups with navigation, folders for linked groups and shelves for inline groups.
local DocumentRegistry = require("document/documentregistry")
local _ = require("gettext")
local UrlUtils = require("lib.url")
local FileUtils = require("lib.file")
local UriTemplate = require("lib.uri_template")
local Entry = require("feed.entry")
local Opds2 = {}

local SHELF_FRAGMENT = "#opdsplus-group="
local hasText = Entry.hasText

local function list(value)
	return type(value) == "table" and value or {}
end

local function isLink(link)
	return type(link) == "table" and type(link.href) == "string" and link.href ~= ""
end

local function isTemplated(link)
	return link.templated == true or UriTemplate.isTemplated(link.href)
end

local function relSet(rel)
	local set = {}
	for _, value in ipairs(type(rel) == "table" and rel or { rel }) do
		if type(value) == "string" then set[value] = true end
	end
	return set
end

function Opds2.shelfIndex(item_url)
	if type(item_url) ~= "string" then return nil end
	return tonumber(item_url:match("#opdsplus%-group=(%d+)$"))
end

local function uiLanguage()
	local settings = rawget(_G, "G_reader_settings")
	local language = type(settings) == "table" and type(settings.readSetting) == "function"
		and settings:readSetting("language")
	return type(language) == "string" and language ~= "" and language or nil
end

local function localized(value, language)
	if type(value) == "string" then return hasText(value) and value or nil end
	if type(value) ~= "table" then return nil end
	local keys = {}
	for key in pairs(value) do
		if type(key) == "string" then keys[#keys + 1] = key end
	end
	table.sort(keys)
	local prefix = language and language:match("^(%a+)")
	if language then
		for _, candidate in ipairs({ language, (language:gsub("_", "-")), prefix }) do
			if hasText(value[candidate]) then return value[candidate] end
		end
		for _, key in ipairs(keys) do
			if prefix and key:match("^(%a+)") == prefix and hasText(value[key]) then return value[key] end
		end
	end
	if hasText(value.en) then return value.en end
	for _, key in ipairs(keys) do
		if hasText(value[key]) then return value[key] end
	end
end

local function contributorNames(value, language, names)
	names = names or {}
	if type(value) == "string" then
		if hasText(value) then names[#names + 1] = value end
	elseif type(value) == "table" then
		if value.name ~= nil then
			local name = localized(value.name, language)
			if name then names[#names + 1] = name end
		else
			for _, each in ipairs(value) do
				if type(each) ~= "table" or each[1] == nil then contributorNames(each, language, names) end
			end
		end
	end
	return names
end

local function joinedContributors(value, language)
	local names = contributorNames(value, language, {})
	return #names > 0 and table.concat(names, ", ") or nil
end

local function languageOf(metadata)
	local tags = {}
	local values = type(metadata.language) == "table" and metadata.language or { metadata.language }
	for _, tag in ipairs(values) do
		if type(tag) == "string" and hasText(tag) then tags[#tags + 1] = tag end
	end
	return #tags > 0 and table.concat(tags, ", ") or nil
end

local function seriesIndex(position)
	if type(position) == "number" then
		if position % 1 == 0 then return string.format("%d", position) end
		return (string.format("%.4f", position):gsub("0+$", ""):gsub("%.$", ""))
	end
	return type(position) == "string" and position:match("^%s*(.-)%s*$") or nil
end

local function seriesOf(metadata, language)
	local belongs = metadata.belongsTo
	if type(belongs) ~= "table" then return nil end
	for _, key in ipairs({ "series", "collection" }) do
		local value = belongs[key]
		local entries = type(value) == "table" and value[1] ~= nil and value or { value }
		for _, entry in ipairs(entries) do
			local name, position = entry, nil
			if type(entry) == "table" then
				name = localized(entry.name, language)
				position = entry.position
			end
			if hasText(name) and (key == "series" or position ~= nil) then
				local normalized = seriesIndex(position)
				return name, normalized ~= "" and normalized or nil
			end
		end
	end
end

local function imagesOf(images, context)
	local first, thumb, image, smallest, largest, smallest_area, largest_area
	for _, candidate in ipairs(list(images)) do
		if isLink(candidate) and not isTemplated(candidate) then
			first = first or candidate
			for rel in pairs(relSet(candidate.rel)) do
				if context.thumbnail_rel[rel] then thumb = thumb or candidate
				elseif context.image_rel[rel] then image = image or candidate end
			end
			local width, height = tonumber(candidate.width), tonumber(candidate.height)
			if width and height and width > 0 and height > 0 then
				local area = width * height
				if not smallest_area or area < smallest_area then smallest, smallest_area = candidate, area end
				if not largest_area or area >= largest_area then largest, largest_area = candidate, area end
			end
		end
	end
	if first then return (thumb or smallest or first).href, (image or largest or first).href end
end

local function finalIndirectType(properties)
	local indirect = type(properties) == "table" and properties.indirectAcquisition
	local final
	for _ = 1, 10 do
		local first = type(indirect) == "table" and indirect[1]
		if type(first) ~= "table" then break end
		final = type(first.type) == "string" and first.type or final
		indirect = first.child
	end
	return final
end

local function hasProvider(mime)
	return FileUtils.mimeExtension(mime, DocumentRegistry) ~= nil
end

local function acquisitionsOf(links, build_href, context, language)
	local acquisitions = {}
	for _, link in ipairs(list(links)) do
		if isLink(link) and not isTemplated(link) then
			local rels, mime = relSet(link.rel), link.type
			local accepted = false
			for rel in pairs(rels) do
				if rel:match(context.acquisition_rel) then
					accepted = true
					break
				end
			end
			if accepted and not hasProvider(mime) then mime = finalIndirectType(link.properties) or mime end
			if rels[context.borrow_rel] then
				acquisitions[#acquisitions + 1] = { type = "borrow" }
			elseif accepted or (not rels.self and not rels.alternate and hasProvider(mime)) then
				acquisitions[#acquisitions + 1] = {
					type = mime, href = build_href(link.href), title = localized(link.title, language),
				}
			end
		end
	end
	return acquisitions
end

local function publicationItem(publication, build_href, context, language, debug_callback)
	if type(publication) ~= "table" then return nil end
	local metadata = type(publication.metadata) == "table" and publication.metadata or {}
	local item = { acquisitions = acquisitionsOf(publication.links, build_href, context, language) }
	local title = localized(metadata.title, language) or _("Unknown")
	local author = joinedContributors(metadata.author, language)
		or joinedContributors(metadata.contributor, language)
	item.title, item.author, item.text = title, author, author and (title .. " - " .. author) or title
	item.series, item.series_index = seriesOf(metadata, language)
	item.publisher = joinedContributors(metadata.publisher, language)
	item.published, item.language = Entry.formatDate(metadata.published), languageOf(metadata)
	local thumbnail, image = imagesOf(publication.images, context)
	item.thumbnail, item.image = thumbnail and build_href(thumbnail), image and build_href(image)
	Entry.selectCover(item, context, title, debug_callback)
	local description = localized(metadata.description, language)
	item.content = hasText(description) and description or nil
	return item
end

local function folderItem(title, href, count)
	local mandatory = count and string.format("%d", count) or nil
	return { text = title, title = title, url = href, acquisitions = {}, mandatory = mandatory }
end

local function groupTitle(group, language)
	local metadata_title = type(group.metadata) == "table" and group.metadata.title
	return localized(metadata_title, language)
end

local function hasItems(group, key)
	return type(group[key]) == "table" and #group[key] > 0
end

local function groupLink(group)
	local target
	for _, link in ipairs(list(group.links)) do
		if isLink(link) and not isTemplated(link) then
			if relSet(link.rel).self then return link end
			target = target or link
		end
	end
	return target
end

local function isShelf(group, language)
	if type(group) ~= "table" or hasItems(group, "navigation") or not hasItems(group, "publications") then
		return false
	end
	return not (groupTitle(group, language) and groupLink(group))
end

local function onlyShelves(catalog, language)
	if #list(catalog.navigation) > 0 or #list(catalog.publications) > 0 then return false end
	local shelves = 0
	for _, group in ipairs(list(catalog.groups)) do
		if isShelf(group, language) then
			shelves = shelves + 1
		elseif type(group) == "table" and (hasItems(group, "navigation") or groupLink(group)) then
			return false
		end
	end
	return shelves > 0
end

function Opds2.map(catalog, item_url, context, debug_callback)
	local items = {}
	if type(catalog) ~= "table" then return items, nil, nil end
	local language = context.language or uiLanguage()
	local shelf = Opds2.shelfIndex(item_url)
	item_url = UrlUtils.stripFragment(item_url)
	local self_link
	for _, link in ipairs(list(catalog.links)) do
		if isLink(link) and relSet(link.rel).self and not isTemplated(link) then
			self_link = link
			break
		end
	end
	local base = self_link and UrlUtils.buildAbsolute(item_url, self_link.href) or item_url
	local function build_href(href)
		return UrlUtils.buildAbsolute(base, href)
	end
	local facet_groups, hrefs, search_url, has_opensearch = {}, {}, nil, false
	for _, link in ipairs(list(catalog.links)) do
		if isLink(link) then
			local rels = relSet(link.rel)
			if rels.search and not context.sync then
				if type(link.type) == "string" and link.type:find(context.search_type) then
					local template = Entry.getSearchTemplate(build_href(link.href), context, debug_callback)
					if template then
						search_url = build_href(template)
						has_opensearch = true
					end
				elseif isTemplated(link) and not has_opensearch then
					local templated = UriTemplate.toSearchUrl(link.href)
					if templated then search_url = build_href(templated) end
				end
			elseif not rels.search and not isTemplated(link) then
				for rel in pairs(rels) do hrefs[rel] = build_href(link.href) end
			end
		end
	end
	items.hrefs = hrefs
	local function addPublications(publications)
		for _, publication in ipairs(list(publications)) do
			local item = publicationItem(publication, build_href, context, language, debug_callback)
			if item then items[#items + 1] = item end
		end
	end
	if shelf then
		items.hrefs = {}
		local group = list(catalog.groups)[shelf]
		if isShelf(group, language) then addPublications(group.publications)
		elseif debug_callback then debug_callback("The feed has no OPDS 2.0 shelf", shelf) end
		return items, nil, search_url
	end
	local function addFacet(group_name, link)
		group_name = group_name or _("Filters")
		local href = build_href(link.href)
		local count = type(link.properties) == "table" and tonumber(link.properties.numberOfItems)
		local group = facet_groups[group_name] or {}
		facet_groups[group_name] = group
		group[#group + 1] = {
			title = localized(link.title, language) or _("Unknown"), href = href,
			["thr:count"] = count and string.format("%d", count) or nil,
			["opds:activeFacet"] = (relSet(link.rel).self or href == item_url) and "true" or nil,
		}
	end
	local function addNavigation(links, group_title)
		for _, link in ipairs(list(links)) do
			if isLink(link) and not isTemplated(link) then
				local rels = relSet(link.rel)
				if rels[context.facet_rel] and not context.sync then
					addFacet(group_title, link)
				elseif not rels[context.facet_rel] and not rels.self then
					local title = localized(link.title, language) or _("Unknown")
					local folder_title = group_title and (group_title .. " - " .. title) or title
					items[#items + 1] = folderItem(folder_title, build_href(link.href))
				end
			end
		end
	end
	addNavigation(catalog.navigation)
	local shelves_in_place = context.sync or onlyShelves(catalog, language)
	for index, group in ipairs(list(catalog.groups)) do
		if type(group) == "table" then
			local title = groupTitle(group, language)
			if hasItems(group, "navigation") then
				addNavigation(group.navigation, title)
			elseif isShelf(group, language) then
				if shelves_in_place then
					addPublications(group.publications)
				else
					local label = title or _("Unknown")
					items[#items + 1] = folderItem(label, item_url .. SHELF_FRAGMENT .. index, #group.publications)
				end
			else
				local target = groupLink(group)
				local metadata = type(group.metadata) == "table" and group.metadata or {}
				if title and target then
					items[#items + 1] = folderItem(title, build_href(target.href), tonumber(metadata.numberOfItems))
				elseif debug_callback then
					debug_callback("Skipping OPDS 2.0 group without a link:", title or index)
				end
			end
		end
	end
	if not context.sync then
		for _, facet in ipairs(list(catalog.facets)) do
			if type(facet) == "table" then
				local name = localized(type(facet.metadata) == "table" and facet.metadata.title, language)
				for _, link in ipairs(list(facet.links)) do
					if isLink(link) and not isTemplated(link) then addFacet(name, link) end
				end
			end
		end
	end
	addPublications(catalog.publications)
	if next(facet_groups) == nil then facet_groups = nil end
	return items, facet_groups, search_url
end

return Opds2
