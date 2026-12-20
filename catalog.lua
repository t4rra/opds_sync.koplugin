-- Catalog configuration helpers shared by the browser, menus and settings.
local socket_url = require("socket.url")
local RequestHeaders = require("lib.headers")
local _ = require("gettext")
local Catalog = {}

function Catalog.session(source)
	return {
		url = source.url,
		title = source.text or source.title,
		username = source.username,
		password = source.password,
		collection = source.collection,
		origin = RequestHeaders.originKey(source.url) or false,
	}
end

function Catalog.context(session, sync)
	session = session or {}
	return {
		username = session.username,
		password = session.password,
		basic_auth_origin = session.origin or false,
		sync = sync,
	}
end

function Catalog.buildRootEntry(server)
	local icons = ((server.sync or server.mirror) and "\u{f46a} " or "") .. (server.username and "\u{f2c0}" or "")
	return {
		text = server.title, mandatory = icons, url = server.url,
		username = server.username, password = server.password,
		headers = server.headers, sync = server.sync, mirror = server.mirror,
		collection = server.collection,
	}
end

function Catalog.rootItems(servers)
	local item_table = {}
	for _, server in ipairs(servers or {}) do
		item_table[#item_table + 1] = Catalog.buildRootEntry(server)
	end
	return item_table
end

function Catalog.edit(servers, item_table, input, item, no_refresh)
	local headers = RequestHeaders.copy(input.headers)
	local url = input.url
	if not url:match("^%a+://") then url = "http://" .. url end
	local server = {
		title = input.title, url = url,
		username = input.username ~= "" and input.username or nil,
		password = input.password ~= "" and input.password or nil,
		sync = input.sync,
		headers = headers and #headers > 0 and headers or nil,
		mirror = input.mirror == true or nil,
		collection = input.collection == true or nil,
	}
	local index = item and item.idx or #servers + 1
	if item then
		local old = servers[index]
		if old and old.url == server.url then server.last_download = old.last_download end
	end
	servers[index] = server
	if not no_refresh then
		local entry = Catalog.buildRootEntry(server)
		item_table[index] = entry
		if item then entry.idx = index end
	end
	return item and -1 or index, not no_refresh
end

function Catalog.delete(servers, item_table, item)
	table.remove(servers, item.idx)
	table.remove(item_table, item.idx)
	return item_table
end

function Catalog.validateUrl(catalog_url)
	local url = type(catalog_url) == "string" and catalog_url:match("^%s*(.-)%s*$") or ""
	if url == "" then return false, _("URL cannot be empty") end
	local scheme = url:match("^(%a+)://")
	url = scheme and scheme:lower() .. url:sub(#scheme + 1) or "http://" .. url
	local parsed = socket_url.parse(url)
	if not parsed then return false, _("Invalid URL format") end
	if not parsed.scheme then return false, _("Missing protocol (http:// or https://)") end
	if parsed.scheme ~= "http" and parsed.scheme ~= "https" then
		return false, _("Only HTTP and HTTPS protocols are supported")
	end
	local host = parsed.host
	if not host or host == "" then return false, _("Missing hostname") end
	local named = host:match("^[%w%._%-]+$")
	local ipv6 = host:match("^[%x:%.]+$") and host:find(":", 1, true)
		and parsed.authority and parsed.authority:find("[" .. host .. "]", 1, true)
	if not (named or ipv6) then return false, _("Invalid hostname format") end
	if parsed.port and parsed.port ~= "" then
		local port = parsed.port:match("^%d+$") and tonumber(parsed.port)
		if not port or port < 1 or port > 65535 then return false, _("Invalid port") end
	end
	return true, url
end

return Catalog
