-- Detects RFC 6570 URI templates in catalog links.
local UriTemplate = {}

function UriTemplate.isTemplated(href)
	return type(href) == "string" and href:find("{[^{}]*}") ~= nil
end

return UriTemplate
