-- URL helpers used by OPDS catalog and feed handling.
local url = require("socket.url")
local Url = {}

function Url.buildAbsolute(base_url, href)
	return url.absolute(base_url, href)
end

function Url.extractFilename(item_url)
	return url.unescape((item_url:gsub("[?#].*", ""):gsub(".*/", "")))
end

function Url.parseContentDisposition(disposition)
	if not disposition then return nil end
	local filename = disposition:match('filename="([^"]+)"') or disposition:match("filename=([^;]+)")
	return filename and url.unescape(filename)
end

function Url.stripFragment(item_url)
	return type(item_url) == "string" and (item_url:gsub("#.*$", "")) or item_url
end

function Url.isSearchable(catalog_url)
	return type(catalog_url) == "string" and catalog_url:match("%%s") ~= nil
end

function Url.buildSearchUrl(template, search_query)
	if not template or not search_query then return nil end
	-- Replacement functions avoid interpreting %XX escapes in the encoded query.
	local function replace()
		return search_query
	end
	return (template:gsub("{searchTerms}", replace):gsub("%%s", replace))
end

function Url.isCatalogNavigationLink(link, catalog_type, catalog_rel)
	return link.type ~= nil and link.type ~= false and link.type:find(catalog_type) ~= nil
		and (not link.rel or catalog_rel[link.rel] == true)
end

function Url.isAcquisitionLink(link, acquisition_pattern)
	return link.rel and link.rel:match(acquisition_pattern)
end

return Url
