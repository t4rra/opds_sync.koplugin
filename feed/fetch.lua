local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template
local Parser = require("feed.parser")
local Http = require("net.http")
local AuthDocument = require("lib.auth_document")
local RequestHeaders = require("lib.headers")
local Url = require("lib.url")
local File = require("lib.file")

local CATALOG_ACCEPT = "application/opds+json, application/atom+xml;profile=opds-catalog, */*"
local CACHE_SLOTS = 20
local cache = {}
local cache_order = {}
local refuses_accept = {}

local function cacheInsert(key, value)
	if not cache[key] then
		cache_order[#cache_order + 1] = key
		if #cache_order > CACHE_SLOTS then cache[table.remove(cache_order, 1)] = nil end
	end
	cache[key] = value
end

local function reportError(message, state)
	if state then
		state.errors[#state.errors + 1] = message
	elseif message.authentication then
		require("ui/uimanager"):show(require("ui/widget/textviewer"):new {
			title = _("Authentication information"), text = message.text,
		})
	else
		require("ui/uimanager"):show(require("ui/widget/infomessage"):new(message))
	end
end

local function catalogSetsAccept(item_url)
	for _, header in ipairs(Http.customHeadersFor(item_url) or {}) do
		if type(header) == "table" and type(header.name) == "string" and header.name:lower() == "accept"
			and RequestHeaders.validate(header.name, header.value) then
			return true
		end
	end
	return false
end

local FeedFetch = {}

function FeedFetch.newRequestState(basic_auth_origin)
	return { cache = {}, refuses_accept = {}, errors = {}, basic_auth_origin = basic_auth_origin }
end

function FeedFetch.applyRequestState(state)
	for key, value in pairs(state.cache) do cacheInsert(key, value) end
	for origin in pairs(state.refuses_accept) do refuses_accept[origin] = true end
	for _, message in ipairs(state.errors) do reportError(message) end
end

function FeedFetch.fetchFeed(item_url, headers_only, username, password, cached, state, basic_auth_origin)
	local BD = require("ui/bidi")
	local socketutil = require("socketutil")
	item_url = Url.stripFragment(item_url)
	if basic_auth_origin == nil and state then basic_auth_origin = state.basic_auth_origin end
	socketutil:set_timeout(socketutil.LARGE_BLOCK_TIMEOUT, socketutil.LARGE_TOTAL_TIMEOUT)
	local own_headers = { ["Accept-Encoding"] = "identity" }
	if cached and not headers_only then
		own_headers["If-None-Match"] = cached.etag
		own_headers["If-Modified-Since"] = cached.last_modified
	end
	local origin = RequestHeaders.originKey(item_url)
	local send_accept = not headers_only and not (origin and refuses_accept[origin]) and not catalogSetsAccept(item_url)
	if send_accept then own_headers.Accept = CATALOG_ACCEPT end
	local request = {
		url = item_url, method = headers_only and "HEAD" or "GET",
		headers = own_headers, user = username, password = password,
	}
	local options = { basic_auth_origin = basic_auth_origin }
	local code, headers, status, info = select(2, Http.request(request, options))
	if send_accept and (code == 406 or code == 415) then
		logger.info("OPDS: the server refused the catalog Accept header, asking again without it:", item_url)
		if origin then
			refuses_accept[origin] = true
			if state then state.refuses_accept[origin] = true end
		end
		own_headers.Accept = nil
		code, headers, status, info = select(2, Http.request(request, options))
	end
	socketutil:reset_timeout()
	if headers_only then return headers end
	if cached and code == 304 then return cached.xml, headers, cached.response_url end
	if code == 200 or code == 401 then
		local document, recognized, err = AuthDocument.parse(info.body, headers and headers["content-type"])
		if not recognized and code == 401 then
			local link = AuthDocument.headerLink(headers and headers.link)
			if link then
				recognized = true
				document, err = Http.fetchAuthDocument(Url.buildAbsolute(info.url, link), info.url)
			end
		end
		if recognized then
			logger.info("OPDS: authentication discovery response")
			reportError({
				text = document and AuthDocument.describe(document) or err, authentication = document ~= nil,
			}, state)
			return nil, nil, nil, true
		end
	end
	if code == 200 then return info.body ~= "" and info.body, headers, info.url end
	local text, icon
	if headers and headers.location and code == 301 then
		text = T(_("The catalog has been permanently moved. Please update catalog URL to '%1'."), BD.url(headers.location))
	elseif headers and headers.location and code == 302
		and info.url:match("^https") and headers.location:match("^http[^s]") then
		text = T(
			_("Insecure HTTPS → HTTP downgrade attempted by redirect from:\n\n'%1'\n\nto\n\n'%2'.\n\nPlease inform the server administrator that many clients disallow this because it could be a downgrade attack."),
			BD.url(info.url), BD.url(headers.location)
		)
		icon = "notice-warning"
	else
		local messages = {
			["401"] = _("Authentication required for catalog. Please add a username and password."),
			["403"] = _("Failed to authenticate. Please check your username and password."),
			["404"] = _("Catalog not found."),
			["406"] = _("Cannot get catalog. Server refuses to serve uncompressed content."),
		}
		text = code and messages[tostring(code)] or T(_("Cannot get catalog. Server response status: %1."), status or code)
	end
	reportError({ text = text, icon = icon }, state)
	logger.dbg(string.format("OPDS: Failed to fetch catalog `%s`: %s", item_url, text))
	return nil
end

function FeedFetch.isWebPage(text)
	if type(text) ~= "string" then return false end
	local head = text:sub(1, 1024):gsub("^\239\187\191", ""):lower():gsub("^%s*<%?xml.-%?>", "")
	while head:match("^%s*<!%-%-.-%-%->") do head = head:gsub("^%s*<!%-%-.-%-%->", "", 1) end
	return head:match("^%s*<!doctype%s+html[%s>]") ~= nil or head:match("^%s*<html[%s>]") ~= nil
end

function FeedFetch.parseFeed(item_url, username, password, debug_callback, state, basic_auth_origin)
	local BD = require("ui/bidi")
	item_url = Url.stripFragment(item_url)
	if basic_auth_origin == nil and state then basic_auth_origin = state.basic_auth_origin end
	local key = "opds|catalog|" .. Http.cacheKey(item_url, username, password, basic_auth_origin)
	local cached = cache[key]
	local feed, headers, response_url, authentication = FeedFetch.fetchFeed(
		item_url, false, username, password, cached, state, basic_auth_origin
	)
	local content_type = headers and headers["content-type"]
	local authentication_link = AuthDocument.headerLink(headers and headers.link)
	if feed and cached and feed == cached.xml then
		content_type = cached.content_type or content_type
		authentication_link = authentication_link or cached.authentication_link
		if debug_callback then debug_callback("Cache hit for", item_url) end
	elseif feed and headers and (headers["etag"] or headers["last-modified"]) then
		local entry = {
			xml = feed, etag = headers["etag"], last_modified = headers["last-modified"],
			content_type = content_type, authentication_link = authentication_link,
			response_url = response_url ~= item_url and response_url or nil,
		}
		cacheInsert(key, entry)
		if state then state.cache[key] = entry end
	end
	if not feed then return nil, authentication end
	if FeedFetch.isWebPage(feed) then
		logger.dbg("OPDS: a web page came back instead of a catalog:", item_url, content_type)
		reportError({
			text = T(
				_("This address is a web page, not an OPDS catalog:\n\n%1\n\nCheck the catalog URL; the server's documentation gives the address of its OPDS feed."),
				BD.url(item_url)
			),
		}, state)
		return nil
	end
	local parsed = Parser.parse(feed, content_type)
	local base = response_url or item_url
	authentication_link = authentication_link or AuthDocument.feedLink(parsed)
	if authentication_link then
		parsed._opdsplus_authentication = { url = Url.buildAbsolute(base, authentication_link), source = base }
	end
	return parsed
end

function FeedFetch.getServerFileName(item_url, filetype, username, password, basic_auth_origin)
	local DocumentRegistry = require("document/documentregistry")
	local headers = FeedFetch.fetchFeed(item_url, true, username, password, nil, nil, basic_auth_origin) or {}
	local filename = Url.parseContentDisposition(headers["content-disposition"])
	local from_location = headers.location and Url.extractFilename(headers.location)
	filename = filename or (from_location ~= "" and from_location) or Url.extractFilename(item_url)
	return File.ensureExtension(filename, filetype, function(suffix)
		return DocumentRegistry:hasProvider("dummy." .. suffix)
	end)
end

function FeedFetch.getSearchTemplate(
	osd_url, search_template_type, username, password, debug_callback, state, basic_auth_origin
)
	local descriptor = FeedFetch.parseFeed(osd_url, username, password, debug_callback, state, basic_auth_origin)
	local description = type(descriptor) == "table" and descriptor.OpenSearchDescription
	for _, candidate in ipairs(description and description.Url or {}) do
		if candidate.type and candidate.template and candidate.type:find(search_template_type) then
			return candidate.template:gsub("{searchTerms}", "%%s")
		end
	end
end

function FeedFetch.genItemTableFromURL(
	item_url, username, password, debug_callback, catalog_parser, state, basic_auth_origin
)
	local BD = require("ui/bidi")
	local ok, catalog, authentication = pcall(
		FeedFetch.parseFeed, item_url, username, password, debug_callback, state, basic_auth_origin
	)
	if ok and (catalog or authentication) then return catalog_parser(catalog, item_url) end
	logger.info("Cannot get catalog info from", item_url, ok and "Failed to fetch or parse feed" or tostring(catalog))
	if not ok then catalog = nil end
	reportError({ text = T(_("Cannot get catalog info from %1"), item_url and BD.url(item_url) or "nil") }, state)
	return catalog_parser(catalog, item_url)
end

return FeedFetch
