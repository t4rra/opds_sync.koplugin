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

function Url.isCatalogNavigationLink(link, catalog_type, catalog_rel)
	return link.type ~= nil and link.type ~= false and link.type:find(catalog_type) ~= nil
		and (not link.rel or catalog_rel[link.rel] == true)
end

function Url.isAcquisitionLink(link, acquisition_pattern)
	return link.rel and link.rel:match(acquisition_pattern)
end

return Url
