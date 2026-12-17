-- Expands RFC 6570 URI templates (levels 1-3); level-4 modifiers are ignored.
local UriTemplate = {}

local OPERATORS = {
	[""] = { first = "", sep = "," },
	["+"] = { first = "", sep = ",", reserved = true },
	["#"] = { first = "#", sep = ",", reserved = true },
	["."] = { first = ".", sep = "." },
	["/"] = { first = "/", sep = "/" },
	[";"] = { first = ";", sep = ";", named = true },
	["?"] = { first = "?", sep = "&", named = true, ifemp = "=" },
	["&"] = { first = "&", sep = "&", named = true, ifemp = "=" },
}
local UNRESERVED = "A-Za-z0-9%-%._~"
local RESERVED = ":/%?#%[%]@!%$&'%(%)%*%+,;="

local function percentEncode(char)
	return string.format("%%%02X", char:byte())
end

local function encodeReserved(value)
	local out, i = {}, 1
	while i <= #value do
		local escape = value:sub(i, i + 2):match("^%%%x%x$")
		local char = value:sub(i, i)
		if escape then
			out[#out + 1] = escape
			i = i + 3
		else
			out[#out + 1] = char:match("[" .. UNRESERVED .. RESERVED .. "]") and char or percentEncode(char)
			i = i + 1
		end
	end
	return table.concat(out)
end

local function variableNames(spec)
	local names = {}
	for varspec in spec:gmatch("[^,]+") do
		names[#names + 1] = varspec:match("^%s*([%w_%.%%]+)")
	end
	return names
end

local function splitExpression(expression)
	local first = expression:sub(1, 1)
	local op = OPERATORS[first] and first or ""
	return op, expression:sub(#op + 1)
end

local function expandExpression(expression, variables)
	local op, spec = splitExpression(expression)
	local rules = OPERATORS[op]
	local parts = {}
	for __, name in ipairs(variableNames(spec)) do
		local value = variables[name]
		value = type(value) == "number" and tostring(value) or value
		if type(value) == "string" then
			local part = rules.reserved and encodeReserved(value) or value:gsub("[^" .. UNRESERVED .. "]", percentEncode)
			if rules.named then
				local suffix = value == "" and (rules.ifemp or "") or "=" .. part
				part = name:gsub("[^" .. UNRESERVED .. "]", percentEncode) .. suffix
			end
			parts[#parts + 1] = part
		end
	end
	if #parts == 0 then return "" end
	return rules.first .. table.concat(parts, rules.sep)
end

function UriTemplate.expand(template, variables)
	variables = variables or {}
	return (template:gsub("{([^{}]*)}", function(expression)
		return expandExpression(expression, variables)
	end))
end

function UriTemplate.variables(template)
	local names, seen = {}, {}
	for expression in template:gmatch("{([^{}]*)}") do
		local _, spec = splitExpression(expression)
		for __, name in ipairs(variableNames(spec)) do
			if not seen[name] then
				names[#names + 1] = name
				seen[name] = true
			end
		end
	end
	return names
end

function UriTemplate.isTemplated(href)
	return type(href) == "string" and href:find("{[^{}]*}") ~= nil
end

local SEARCH_VARIABLES = { "query", "searchTerms", "q", "term", "search", "title" }
local SENTINEL = "OPDSPLUSSEARCHTERMS"

function UriTemplate.toSearchUrl(template)
	if type(template) ~= "string" then return nil end
	local names = UriTemplate.variables(template)
	local search_variable = #names == 1 and names[1]
	local joined = "," .. table.concat(names, ",") .. ","
	for __, candidate in ipairs(SEARCH_VARIABLES) do
		if not search_variable and joined:find("," .. candidate .. ",", 1, true) then search_variable = candidate end
	end
	if not search_variable then return nil end
	return (UriTemplate.expand(template, { [search_variable] = SENTINEL }):gsub(SENTINEL, "%%s"))
end

return UriTemplate
