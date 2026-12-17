local Headers = require("lib.headers")
local Http = require("net.http")
local Json = require("lib.json")
local Entry = require("feed.entry")
local logger = require("logger")
local ltn12 = require("ltn12")
local socketutil = require("socketutil")
local url = require("socket.url")
local _ = require("gettext")
local Provider = {}
Provider.__index = Provider

local function fail(message, code)
	logger.warn("OPDS Sync stream progress:", message, code)
	return nil, message
end

local function integer(value, minimum, maximum)
	return type(value) == "number" and value >= minimum and value <= (maximum or 2147483647) and value % 1 == 0
end

local function validModified(value)
	return value == nil or (type(value) == "string" and #value <= 64)
end

local function unsupported() return fail(_("Streaming progress synchronization is not supported for this catalog link."), "UNSUPPORTED") end
local function invalid() return fail(_("The server returned invalid reading progress."), "INVALID") end
local function changedCount() return fail(_("The page count changed. Refresh the catalog before synchronizing progress."), "COUNT_CHANGED") end

function Provider.new(stream_url, count, catalog_url, username, password)
	local origin = Headers.originKey(catalog_url)
	local stream, catalog = origin and url.parse(stream_url), origin and url.parse(catalog_url)
	if Headers.originKey(stream_url) ~= origin or not stream or not catalog or stream.userinfo
		or catalog.userinfo or not integer(count, 1) then
		return unsupported()
	end
	if (username ~= nil and type(username) ~= "string") or (password ~= nil and type(password) ~= "string") then
		return fail(_("Invalid catalog credentials."), "INVALID")
	end
	local provider = Entry.parseKavitaStream(stream_url)
	if provider then
		local prefix, key = (catalog.path or ""):match("^(.-)/api/opds/([^/]+)")
		if not prefix or url.unescape(key) ~= url.unescape(provider.api_key)
			or provider.base ~= url.build { scheme = stream.scheme, authority = stream.authority, path = prefix }
			or not integer(tonumber(provider.chapter), 1) then return unsupported() end
		provider.kind = "kavita"
	else
		local prefix, book = (stream.path or ""):match("^(.-)/opds/v1%.2/books/([^/]+)/pages/{pageNumber}$")
		local root = (catalog.path or ""):match("^(.-)/opds/v1%.2/") or (catalog.path or ""):match("^(.-)/opds/v1%.2$")
		local decoded = book and url.unescape(book)
		if not prefix or root ~= prefix or not decoded or not decoded:match("^[%w_%-]+$") then return unsupported() end
		provider = { kind = "komga", book = decoded, base = url.build { scheme = stream.scheme, authority = stream.authority, path = prefix } }
	end
	provider.count, provider.origin, provider.username, provider.password = count, origin, username, password
	return setmetatable(provider, Provider)
end

function Provider.lookup(stream_url, username, password, basic_auth_origin)
	local kavita = Entry.parseKavitaStream(stream_url)
	if not kavita then return nil end
	return setmetatable({
		kind = "kavita", base = kavita.base, api_key = kavita.api_key, chapter = kavita.chapter,
		username = username, password = password, redirects = 5,
		origin = basic_auth_origin == nil and stream_url or basic_auth_origin,
	}, Provider)
end

function Provider:request(method, endpoint, expected_code, body, token)
	local headers = { Accept = "application/json", ["Accept-Encoding"] = "identity", ["Cache-Control"] = "no-cache" }
	if token then headers.Authorization = "Bearer " .. token end
	if body then headers["Content-Type"], headers["Content-Length"] = "application/json", tostring(#body) end
	socketutil:set_timeout(socketutil.FILE_BLOCK_TIMEOUT, socketutil.FILE_TOTAL_TIMEOUT)
	local ok, code, response_headers, __, info = Http.request({
		url = self.base .. endpoint, method = method, headers = headers, user = self.username, password = self.password,
		source = body and ltn12.source.string(body) or nil,
	}, {
		basic_auth_origin = self.origin,
		max_redirects = (self.redirects and method ~= "POST") and self.redirects or 0,
		max_bytes = 1024 * 1024, total_timeout = true,
	})
	socketutil:reset_timeout()
	if not ok or code ~= expected_code or not response_headers then
		return fail(_("Could not communicate with the server's reading-progress API."), type(code) == "number" and code or "NETWORK")
	end
	local text = (info and info.body) or ""
	if expected_code == 204 then return text end
	return Json.decode(text) or {}
end

function Provider:authenticate()
	if self.kind ~= "kavita" then return true, nil end
	local auth, err = self:request("POST", "/api/Plugin/authenticate?apiKey=" .. self.api_key .. "&pluginName=KOReader-OPDS", 200)
	if not auth then return nil, err end
	if type(auth) ~= "table" or type(auth.token) ~= "string" or not auth.token:find("%S")
		or not Headers.validate("Authorization", "Bearer " .. auth.token) then
		return fail(_("The server returned an invalid progress authentication response."), "INVALID")
	end
	return true, auth.token
end

function Provider:read(token)
	if self.kind == "kavita" then
		local chapter, err = self:request("GET", "/api/Reader/chapter-info?chapterId=" .. self.chapter .. "&extractPdf=true", 200, nil, token)
		if not chapter then return nil, err end
		if type(chapter) ~= "table" or not integer(chapter.pages, 1) then return invalid() end
		if chapter.pages ~= self.count then return changedCount() end
		for _, field in ipairs({ "volumeId", "seriesId", "libraryId" }) do
			if not integer(chapter[field], 1) then return invalid() end
		end
		local progress, read_err = self:request("GET", "/api/Reader/get-progress?chapterId=" .. self.chapter, 200, nil, token)
		if not progress then return nil, read_err end
		if type(progress) ~= "table" or progress.chapterId ~= tonumber(self.chapter)
			or not integer(progress.pageNum, 0, self.count) or not validModified(progress.lastModifiedUtc) then return invalid() end
		if (progress.bookScrollId ~= nil and progress.bookScrollId ~= "")
			or (progress.koboSpan ~= nil and progress.koboSpan ~= "") then
			return fail(_("The server's document locator cannot be synchronized with a page stream."), "UNSUPPORTED")
		end
		return {
			position = progress.pageNum, page = math.min(progress.pageNum + 1, self.count), completed = progress.pageNum == self.count,
			modified = progress.lastModifiedUtc, volume = chapter.volumeId, series = chapter.seriesId, library = chapter.libraryId,
		}
	end
	local book, err = self:request("GET", "/api/v1/books/" .. self.book, 200)
	if not book then return nil, err end
	if type(book) ~= "table" or book.id ~= self.book or type(book.media) ~= "table" or not integer(book.media.pagesCount, 1) then return invalid() end
	if book.media.pagesCount ~= self.count then return changedCount() end
	local progress = book.readProgress
	if progress == nil then return { position = 0, page = 1, completed = false } end
	if type(progress) ~= "table" or not integer(progress.page, 0, self.count)
		or type(progress.completed) ~= "boolean" or not validModified(progress.lastModified) then return invalid() end
	return { position = progress.page, page = math.max(progress.page, 1), completed = progress.completed, modified = progress.lastModified }
end

function Provider:pull()
	local ok, token = self:authenticate()
	if not ok then return nil, token end
	return self:read(token)
end

function Provider.same(left, right)
	return type(left) == "table" and type(right) == "table" and left.position == right.position and left.completed == right.completed and left.modified == right.modified
end

function Provider:target(page) return self.kind == "kavita" and page < self.count and page - 1 or page, page == self.count end

function Provider:synchronize(expected, page)
	if not integer(page, 1, self.count) then return fail(_("Invalid streaming progress position."), "INVALID") end
	local ok, token = self:authenticate()
	if not ok then return nil, token end
	local remote, err = self:read(token)
	if not remote then return nil, err end
	local target, completed = self:target(page)
	if remote.position == target and remote.completed == completed then return { remote = remote, written = false } end
	if not Provider.same(expected, remote) then return { remote = remote, conflict = true } end
	if self.kind == "kavita" then
		local body = string.format('{"volumeId":%d,"chapterId":%d,"pageNum":%d,"seriesId":%d,"libraryId":%d}',
			remote.volume, tonumber(self.chapter), target, remote.series, remote.library)
		local response, write_err = self:request("POST", "/api/Reader/progress", 200, body, token)
		if not response then return nil, write_err end
		if response ~= true then return invalid() end
	else
		local response, write_err = self:request("PATCH", "/api/v1/books/" .. self.book .. "/read-progress", 204, string.format('{"page":%d}', target))
		if not response then return nil, write_err end
	end
	local updated, read_err = self:read(token)
	if not updated then return nil, read_err end
	return { remote = updated, written = true, conflict = updated.position ~= target or updated.completed ~= completed or nil }
end
return Provider
