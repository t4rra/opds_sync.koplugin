-- Catalog request headers: validated { name = ..., value = ... } lists scoped to a URL origin.
local RequestHeaders = {}

-- Framing headers are controlled by the HTTP client; custom headers may never replace them.
local RESERVED = " accept-encoding connection content-length host keep-alive "
	.. "proxy-connection te trailer transfer-encoding upgrade "
local DEFAULT_PORTS = { http = 80, https = 443 }

local function isHeader(header)
	return type(header) == "table"
		and type(header.name) == "string"
		and type(header.value) == "string"
end

function RequestHeaders.validate(name, value)
	if type(name) ~= "string" or not name:match("^[A-Za-z0-9!#$%%&'*+%-%.%^_`|~]+$") then return false, "name" end
	if RESERVED:find(" " .. name:lower() .. " ", 1, true) then return false, "reserved" end
	if type(value) ~= "string" or value:match("^%s*$") or value:find("[%z\1-\8\10-\31\127]") then return false, "value" end
	return true
end

function RequestHeaders.parse(text)
	local list, seen = {}, {}
	local line_number = 0
	local normalized = ((text or ""):gsub("\r\n?", "\n")) .. "\n"
	for line in normalized:gmatch("(.-)\n") do
		line_number = line_number + 1
		if not line:match("^%s*$") then
			local name, value = line:match("^([^:]*):(.*)$")
			if not name then return nil, line_number, "format" end
			name = name:match("^%s*(.-)%s*$")
			value = value:match("^%s*(.-)%s*$")
			local ok, reason = RequestHeaders.validate(name, value)
			if not ok then return nil, line_number, reason, name end
			local key = name:lower()
			if seen[key] then return nil, line_number, "duplicate", name end
			seen[key] = true
			list[#list + 1] = { name = name, value = value }
		end
	end
	return list
end

function RequestHeaders.format(list)
	local lines = {}
	for __, header in ipairs(list or {}) do
		if isHeader(header) then
			lines[#lines + 1] = header.name .. ": " .. header.value
		end
	end
	return table.concat(lines, "\n")
end

function RequestHeaders.copy(list)
	if type(list) ~= "table" then return nil end
	local copy = {}
	for __, header in ipairs(list) do
		if isHeader(header) then
			copy[#copy + 1] = { name = header.name, value = header.value }
		end
	end
	return copy
end

function RequestHeaders.originKey(url)
	if type(url) ~= "string" then return nil end
	local scheme, rest = url:match("^(%a[%w+.-]*)://(.*)$")
	scheme = scheme and scheme:lower()
	local default_port = scheme and DEFAULT_PORTS[scheme]
	if not default_port then return nil end
	local authority = rest:match("^[^/?#]*"):gsub("^.*@", "") -- drop user:password@
	local pattern = authority:sub(1, 1) == "[" and "^(%[[^%]]+%]):?(%d*)$" or "^([^:]+):?(%d*)$"
	local host, port = authority:match(pattern)
	if not host or not port then return nil end
	return scheme .. "://" .. host:lower() .. ":" .. (tonumber(port) or default_port)
end

function RequestHeaders.forUrl(servers, url)
	local key = RequestHeaders.originKey(url)
	if not key or type(servers) ~= "table" then return nil end
	for __, server in ipairs(servers) do
		if type(server) == "table" and type(server.headers) == "table"
			and #server.headers > 0 and RequestHeaders.originKey(server.url) == key then
			return server.headers
		end
	end
end

function RequestHeaders.apply(headers, list)
	if type(list) ~= "table" then return headers end
	local present = {}
	for name in pairs(headers or {}) do
		present[tostring(name):lower()] = true
	end
	for __, header in ipairs(list) do
		if type(header) == "table" and RequestHeaders.validate(header.name, header.value)
			and not present[header.name:lower()] then
			local key = header.name:lower()
			present[key] = true
			headers = headers or {}
			headers[header.name] = header.value
		end
	end
	return headers
end

return RequestHeaders
