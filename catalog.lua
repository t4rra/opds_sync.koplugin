-- Catalog configuration helpers shared by the browser, menus and settings.
local socket_url = require("socket.url")
local RequestHeaders = require("lib.headers")
local _ = require("gettext")
local Catalog = {}

function Catalog.buildRootEntry(server)
	local icons = ((server.sync or server.mirror) and "\u{f46a} " or "") .. (server.username and "\u{f2c0}" or "")
	return {
		text = server.title, mandatory = icons, url = server.url,
		username = server.username, password = server.password, raw_names = server.raw_names,
		headers = server.headers, searchable = server.url and server.url:match("%%s") and true or false,
		sync = server.sync, mirror = server.mirror, stream_sync = server.stream_sync,
	}
end

function Catalog.rootItems(servers, downloads)
	local item_table = { { text = _("Downloads"), mandatory = #(downloads or {}) } }
	for _, server in ipairs(servers or {}) do
		item_table[#item_table + 1] = Catalog.buildRootEntry(server)
	end
	return item_table
end

function Catalog.edit(servers, item_table, fields, item, no_refresh)
	local headers = RequestHeaders.copy(fields[7])
	local url = fields[2]
	if not url:match("^%a+://") then url = "http://" .. url end
	local server = {
		title = fields[1], url = url,
		username = fields[3] ~= "" and fields[3] or nil, password = fields[4] ~= "" and fields[4] or nil,
		raw_names = fields[5], sync = fields[6],
		headers = headers and #headers > 0 and headers or nil,
		stream_sync = fields[8] == true or nil, mirror = fields[9] == true or nil,
	}
	local index = item and item.idx or #servers + 2
	if item then
		local old = servers[index - 1]
		server.is_default = old and old.is_default or nil
		if old and old.url == server.url then server.last_download = old.last_download end
	end
	servers[index - 1] = server
	local entry = Catalog.buildRootEntry(server)
	item_table[index] = entry
	if item then entry.idx = index end
	return index, item and -1 or index, not no_refresh
end

function Catalog.delete(servers, item_table, item)
	table.remove(servers, item.idx - 1)
	table.remove(item_table, item.idx)
	return item_table
end

function Catalog.updateField(server, name, value)
	server[name] = value
end

local function findBy(servers, matches)
	for index, server in ipairs(servers or {}) do
		if matches(server) then return server, index end
	end
end

function Catalog.findDefault(servers)
	return findBy(servers, function(server) return server.is_default end)
end

function Catalog.setDefault(servers, default_server)
	for _, server in ipairs(servers or {}) do
		server.is_default = (server == default_server) or nil
	end
end

function Catalog.findByUrl(servers, catalog_url)
	return findBy(servers, function(server) return server.url == catalog_url end)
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

function Catalog.getSyncEnabledCatalogs(servers)
	local sync_catalogs = {}
	for _, server in ipairs(servers or {}) do
		if server.sync or server.mirror then sync_catalogs[#sync_catalogs + 1] = server end
	end
	return sync_catalogs
end

return Catalog
