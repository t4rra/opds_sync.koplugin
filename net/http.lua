-- HTTP client: manual redirects with per-origin credential and header scoping.
local logger = require("logger")
local _ = require("gettext")
local Headers = require("lib.headers")
local Url = require("lib.url")
local socket_url = require("socket.url")
local Http = {}

local Errors = {}
for name in ("UNSUPPORTED_PROTOCOL TIMEOUT NETWORK_ERROR AUTH_REQUIRED AUTH_FAILED "
	.. "SERVER_ERROR INCOMPLETE_CONTENT INSECURE_REDIRECT HOST_NOT_ALLOWED TOO_LARGE"):gmatch("%S+") do
	Errors[name] = name
end
Http.Errors = Errors

local MAX_REDIRECTS = 5
local DEFAULT_TIMEOUT = 10
local MAX_TIME = 30
local CA_FILE = "data/ca-bundle.crt"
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
		if not origin then return nil, Errors.UNSUPPORTED_PROTOCOL, nil, nil, info end
		if options.https_only and not isHttps(origin) then
			return nil, info.redirects > 0 and Errors.INSECURE_REDIRECT or Errors.UNSUPPORTED_PROTOCOL, nil, nil, info
		end
		if options.allow_host then
			local parsed = socket_url.parse(url)
			local host = parsed and parsed.host
			if not host or not options.allow_host(host:lower()) then return nil, Errors.HOST_NOT_ALLOWED, nil, nil, info end
		end
		local sink, chunks, sink_error
		if options.sink then
			sink, sink_error = options.sink()
		else
			chunks = {}
			local base_sink = options.total_timeout
				and require("socketutil").table_sink(chunks)
				or require("ltn12").sink.table(chunks)
			local size = 0
			sink = function(chunk, err)
				size = size + (chunk and #chunk or 0)
				if options.max_bytes and size > options.max_bytes then return nil, Errors.TOO_LARGE end
				return base_sink(chunk, err)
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
		if options.custom_headers ~= false then headers = Headers.apply(headers, Http.customHeadersFor(url)) end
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
				local target_origin = Headers.originKey(target)
				if not target_origin or (isHttps(origin) and not isHttps(target_origin) and not options.https_only) then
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

function Http.fetchAuthDocument(address, source)
	local Document = require("lib.auth_document")
	local Tls = require("lib.tls")
	local parsed = type(address) == "string" and socket_url.parse(address)
	local source_origin = Headers.originKey(source)
	if not parsed or parsed.scheme ~= "https" or parsed.userinfo
		or address:find("[%z\1-\32\127]") or address:find("\\", 1, true)
		or not source_origin or Headers.originKey(address) ~= source_origin then
		logger.warn("OPDS: refusing unscoped authentication discovery")
		return nil, _("The authentication document must use HTTPS on the catalog's own server. No request was sent.")
	end
	if require("libs/libkoreader-lfs").attributes(CA_FILE, "mode") ~= "file" then
		logger.warn("OPDS: authentication discovery has no CA bundle")
		return nil, _("The certificate trust bundle is unavailable. Authentication discovery was not attempted.")
	end
	local socketutil = require("socketutil")
	local request = Tls.options(CA_FILE)
	request.url, request.method = address, "GET"
	request.headers = { Accept = Document.TYPE, ["Accept-Encoding"] = "identity" }
	socketutil:set_timeout(socketutil.LARGE_BLOCK_TIMEOUT, socketutil.LARGE_TOTAL_TIMEOUT)
	local ok, code, headers, __, info = Http.request(request, {
		https_only = true, basic_auth_origin = false, custom_headers = false,
		max_redirects = 0, max_bytes = Document.MAX_BYTES, total_timeout = true,
	})
	socketutil:reset_timeout()
	if not ok or code ~= 200 or not headers then
		logger.warn("OPDS: authentication discovery request failed")
		return nil, _("Could not securely load the authentication document. Check its address and certificate.")
	end
	local document, recognized, err = Document.parse(info.body, headers["content-type"])
	if not recognized or not document then
		logger.warn("OPDS: invalid authentication discovery response")
		return nil, err or _("The linked resource is not an OPDS authentication document.")
	end
	return document
end

return Http
