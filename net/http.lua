-- HTTP client: manual redirects with per-origin credential and header scoping.
local logger = require("logger")
local Headers = require("lib.headers")
local Url = require("lib.url")
local socket_url = require("socket.url")
local Http = {}

local MAX_REDIRECTS = 5
local DEFAULT_TIMEOUT = 10
local MAX_TIME = 30
local REDIRECT_STATUSES = { [301] = true, [302] = true, [303] = true, [307] = true, [308] = true }
local CREDENTIAL_HEADERS = { authorization = true, cookie = true, ["proxy-authorization"] = true }
local STATUS_ERRORS = { [401] = "Authentication required (401)", [403] = "Authentication failed (403)" }
local catalogs

function Http.setCatalogs(servers)
	catalogs = servers
end

function Http.customHeadersFor(url)
	return Headers.forUrl(catalogs, url)
end

-- Missing provenance is not inferred from the destination.
function Http.basicCredentialsFor(url, origin, username, password)
	local key = Headers.originKey(origin)
	if key and Headers.originKey(url) == key then return username, password end
	if username or password then logger.dbg("OPDS: withholding Basic credentials outside their catalog origin") end
	return nil, nil
end

function Http.cacheKey(url, username, password, basic_auth_origin)
	local parts = { "request-cache-v2" }
	local function add(value)
		parts[#parts + 1] = value == nil and "-" or #value .. ":" .. value
	end
	add(url)
	add(Headers.originKey(basic_auth_origin == nil and url or basic_auth_origin))
	add(username)
	add(password)
	for __, catalog in ipairs(type(catalogs) == "table" and catalogs or {}) do
		local origin = type(catalog) == "table" and Headers.originKey(catalog.url)
		if origin and type(catalog.headers) == "table" and #catalog.headers > 0 then
			add(origin)
			for ___, header in ipairs(catalog.headers) do
				if type(header) == "table" and Headers.validate(header.name, header.value) then
					add(header.name:lower())
					add(header.value)
				end
			end
			add(nil)
		end
	end
	return "request-v2:" .. require("ffi/sha2").sha256(table.concat(parts))
end

local function isHttps(origin)
	return origin ~= nil and origin:sub(1, 6) == "https:"
end

function Http.request(request, options)
	options = options or {}
	local http = require("socket.http")
	local max_redirects = options.max_redirects or MAX_REDIRECTS
	local first_origin = Headers.originKey(request.url)
	local basic_origin = options.basic_auth_origin == nil and first_origin or options.basic_auth_origin
	local follows = request.source == nil
		and (request.method == nil or request.method == "GET" or request.method == "HEAD")
	local url = request.url
	local info = { url = url, redirects = 0 }
	local last_location
	while true do
		info.url = url
		local origin = Headers.originKey(url)
		if not origin then return nil, "UNSUPPORTED_PROTOCOL", nil, nil, info end
		local sink, chunks, sink_error
		if options.sink then
			sink, sink_error = options.sink()
		else
			chunks = {}
			if options.total_timeout then
				sink = require("socketutil").table_sink(chunks)
			else
				sink = require("ltn12").sink.table(chunks)
			end
		end
		if not sink then return nil, sink_error, nil, nil, info end
		local same_origin = Headers.originKey(url) == first_origin
		local headers = request.headers and {} or nil
		for name, value in pairs(request.headers or {}) do
			if same_origin or not CREDENTIAL_HEADERS[tostring(name):lower()] then
				headers[name] = value
			end
		end
		headers = Headers.apply(headers, Http.customHeadersFor(url))
		local hop = {}
		for key, value in pairs(request) do
			hop[key] = value
		end
		hop.url = url
		hop.redirect = false
		hop.sink = sink
		hop.headers = headers
		hop.user, hop.password = Http.basicCredentialsFor(url, basic_origin, request.user, request.password)
		local ok, code, response_headers, status = http.request(hop)
		if not ok then return nil, code, nil, nil, info end
		info.body = chunks and table.concat(chunks) or nil
		local target
		if follows and info.redirects < max_redirects and REDIRECT_STATUSES[code]
			and response_headers and response_headers.location then
			local location = response_headers.location:match("^%s*(.-)%s*$")
			if location ~= "" then
				target = Url.buildAbsolute(url, location:gsub(" ", "%%20"))
				local target_origin = target and Headers.originKey(target)
				local downgrade = target_origin and isHttps(origin) and not isHttps(target_origin)
				if not target_origin or downgrade then
					if downgrade then info.blocked_downgrade = { from = url, to = target } end
					target = nil
				end
			end
		end
		if not target then
			if info.redirects > 0 and last_location and response_headers then
				response_headers.location = response_headers.location or last_location
			end
			return 1, code, response_headers, status, info
		end
		last_location = response_headers.location
		info.redirects = info.redirects + 1
		url = target
	end
end

function Http.downgradeMessage(downgrade)
	local BD = require("ui/bidi")
	local _ = require("gettext")
	local T = require("ffi/util").template
	return T(
		_("Insecure HTTPS → HTTP downgrade attempted by redirect from:\n\n'%1'\n\nto\n\n'%2'.\n\nPlease inform the server administrator that many clients disallow this because it could be a downgrade attack."),
		BD.url(downgrade.from), BD.url(downgrade.to)
	)
end

function Http.fetch(url, timeout, maxtime, username, password, basic_auth_origin)
	local socket = require("socket")
	local socketutil = require("socketutil")
	local parsed = type(url) == "string" and socket_url.parse(url)
	if not parsed or not parsed.host or not (parsed.scheme == "http" or parsed.scheme == "https") then
		return false, "Unsupported protocol"
	end
	socketutil:set_timeout(timeout or DEFAULT_TIMEOUT, maxtime or MAX_TIME)
	local request = { url = url, method = "GET", user = username, password = password }
	local options = { total_timeout = maxtime ~= nil, basic_auth_origin = basic_auth_origin }
	local code, headers, status, info = socket.skip(1, Http.request(request, options))
	socketutil:reset_timeout()
	local content = info.body or ""
	if code == socketutil.TIMEOUT_CODE or code == socketutil.SSL_HANDSHAKE_CODE
		or code == socketutil.SINK_TIMEOUT_CODE then
		logger.warn("request interrupted:", code)
		return false, tostring(code)
	end
	if headers == nil then
		logger.warn("No HTTP headers:", status or code or "network unreachable")
		return false, "Network or remote server unavailable"
	end
	if not code or code < 200 or code > 299 then
		logger.warn("HTTP status not okay:", status or code or "network unreachable")
		return false, STATUS_ERRORS[code] or "Remote server error or unavailable"
	end
	local expected = headers["content-length"]
	if expected and #content ~= tonumber(expected) then return false, "Incomplete content received" end
	return true, content
end

return Http
