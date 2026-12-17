-- Minimal busted bootstrap: no KOReader install, no network.
if type(package.loaded.helper) == "table" then return package.loaded.helper end
local lfs = require("lfs")
local helper = {}
package.loaded.helper = helper
local function absolute(path) return path:sub(1, 1) == "/" and path or (lfs.currentdir() .. "/" .. path:gsub("^%./", "")) end
helper.spec_dir = absolute(debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or "spec"):gsub("/$", "")
helper.root = absolute(os.getenv("PLUGIN_ROOT") or helper.spec_dir:match("^(.*)/spec_new$")
	or helper.spec_dir:match("^(.*)/spec$") or lfs.currentdir()):gsub("/$", "")
package.path = helper.root .. "/?.lua;" .. helper.spec_dir .. "/?.lua;" .. package.path
local tmpdirs, tmp_counter = {}, 0
local function removeTree(path)
	local mode = lfs.attributes(path, "mode")
	if not mode then return end
	if mode ~= "directory" then os.remove(path) else
		for name in lfs.dir(path) do if name ~= "." and name ~= ".." then removeTree(path .. "/" .. name) end end
		lfs.rmdir(path)
	end
end
function helper.tmpdir()
	local base = (os.getenv("TMPDIR") or "/tmp"):gsub("/$", ""); tmp_counter = tmp_counter + 1
	local path = string.format("%s/opds_plus_spec_%d_%d", base, os.time(), tmp_counter)
	assert(lfs.mkdir(path), "could not create " .. path); tmpdirs[#tmpdirs + 1] = path; return path
end
local baseline_names = {}
local function baseline(name, factory) baseline_names[#baseline_names + 1] = name; package.preload[name] = factory end
baseline("gettext", function()
	local g = {}
	function g.ngettext(s, p, n) return n == 1 and s or p end
	function g.pgettext(_, msgid) return msgid end
	function g.npgettext(_, s, p, n) return n == 1 and s or p end
	return setmetatable(g, { __call = function(_, msgid) return msgid end })
end)

baseline("logger", function()
	local logger = { calls = {} }
	for _, level in ipairs({ "dbg", "info", "warn", "err" }) do logger[level] = function(...) logger.calls[#logger.calls + 1] = { level = level, ... } end end
	return logger
end)
baseline("json", function()
	local null = setmetatable({}, { __tostring = function() return "null" end })
	return { util = { null = null }, decode = setmetatable({}, { __call = function(_, text)
		local value, _, err = require("dkjson").decode(text, 1, null); if err then error(err) end; return value
	end }) }
end)
baseline("ffi/util", function()
	local function template(str, ...)
		if select("#", ...) == 0 then return str end
		local params = { ... }
		return (str:gsub("%%([1-9][0-9]?)", function(i) return tostring(params[tonumber(i)]) end))
	end
	return { template = template }
end)
baseline("util", function() return dofile(helper.spec_dir .. "/util.lua") end)
baseline("libs/libkoreader-lfs", function() return lfs end)
baseline("datastorage", function()
	local root = helper.tmpdir()
	return { getDataDir = function() return root end, getFullDataDir = function() return root end, getSettingsDir = function() return root .. "/settings" end }
end)
baseline("luasettings", function()
	return { new = function() return { readSetting = function(_, _, d) return d end, saveSetting = function() end, flush = function() end } end }
end)
function helper.mkdirp(path)
	if lfs.attributes(path, "mode") == "directory" then return end
	local parent = path:match("^(.*)/[^/]+$"); if parent and parent ~= "" then helper.mkdirp(parent) end; assert(lfs.mkdir(path))
end
function helper.write(path, content)
	local parent = path:match("^(.*)/[^/]+$"); if parent then helper.mkdirp(parent) end
	local file = assert(io.open(path, "wb")); file:write(content); file:close()
end
function helper.read(path)
	local file = io.open(path, "rb"); if not file then return nil end; local content = file:read("*a"); file:close(); return content
end
function helper.exists(path) return lfs.symlinkattributes(path, "mode") ~= nil end
function helper.mode(path) return lfs.symlinkattributes(path, "mode") end
function helper.fake_http()
	local fake = { requests = {}, routes = {} }
	function fake:on(match, response) self.routes[#self.routes + 1] = { match = match, response = response }; return self end
	function fake.request(req, options)
		local url = type(req) == "string" and req or req.url
		local method = type(req) == "string" and "GET" or (req.method or "GET")
		local headers = type(req) == "table" and req.headers or {}
		local body
		if type(req) == "table" then
			if req.source then
				local chunks = {}; while true do local chunk = req.source(); if not chunk then break end; chunks[#chunks + 1] = chunk end; body = table.concat(chunks)
			elseif req.body then body = req.body end
		end
		local record = { url = url, method = method, headers = {}, body = body, options = options, raw = type(req) == "table" and req or nil }
		for key, value in pairs(headers) do record.headers[key] = value end
		if type(req) == "table" then record.user, record.password, record.redirect = req.user, req.password, req.redirect end; fake.requests[#fake.requests + 1] = record
		local response, match
		for _, route in ipairs(fake.routes) do match = route.match or route.url; if (type(match) == "string" and match == url) or (type(match) == "function" and match(url, req)) then response = route.response; break end end
		if response == nil then return nil, "connection refused" end
		if type(response) == "function" then response = response(req, body, options) end
		if response.error then return nil, response.error end
		local code, response_body, response_headers = response.code or 200, response.body or "", {}
		for name, value in pairs(response.headers or {}) do response_headers[name:lower()] = value end
		local function send_sink(sink)
			if response_body ~= "" then local ok, err = sink(response_body); if not ok then return nil, err end end; sink(nil); return true
		end
		if options and options.sink then
			local sink, err = options.sink(); if not sink then return nil, err end; local ok, sink_err = send_sink(sink); if not ok then return nil, sink_err end
		elseif type(req) == "table" and req.sink and not (method == "HEAD" or code == 204 or code == 304 or code < 200) then
			local ok, err = send_sink(req.sink); if not ok then return nil, err end
		end
		return 1, code, response_headers, response.status or ("HTTP/1.1 " .. tostring(code)), { url = url, redirects = 0, body = response.body or "" }
	end
	return fake
end
local overridden, saved_globals = {}, {}
function helper.stub(name, value)
	if overridden[name] == nil then overridden[name] = { loaded = package.loaded[name], preload = package.preload[name] } end
	package.preload[name], package.loaded[name] = nil, value
end
function helper.global(name, value)
	if saved_globals[name] == nil then saved_globals[name] = { value = _G[name] } end; _G[name] = value
end
function helper.load(name, stubs)
	for stub_name, value in pairs(stubs or {}) do helper.stub(stub_name, value) end; return require(name)
end
local function is_plugin_module(name)
	if lfs.attributes(helper.root .. "/" .. name:gsub("%.", "/") .. ".lua", "mode") == "file" then return true end
	local prefix = name:match("^([^%.]+)[%./]")
	return prefix == "lib" or prefix == "net" or prefix == "feed" or prefix == "ui"
end
function helper.reset()
	for name in pairs(package.loaded) do if is_plugin_module(name) then package.loaded[name] = nil end end
	for name, saved in pairs(overridden) do package.loaded[name], package.preload[name] = saved.loaded, saved.preload end
	overridden = {}
	for name, saved in pairs(saved_globals) do _G[name] = saved.value end
	saved_globals = {}
	for _, name in ipairs(baseline_names) do package.loaded[name] = nil end
	for i = #tmpdirs, 1, -1 do removeTree(tmpdirs[i]); tmpdirs[i] = nil end
end
return helper
