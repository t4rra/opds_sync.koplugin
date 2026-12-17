local helper = require("helper")
local eq, same, is_nil, is_true, is_false, match = assert.equals, assert.same, assert.is_nil, assert.is_true, assert.is_false, assert.matches

local function new_socketutil()
	local s = { DEFAULT_BLOCK_TIMEOUT = 60, DEFAULT_TOTAL_TIMEOUT = -1, LARGE_BLOCK_TIMEOUT = 10, LARGE_TOTAL_TIMEOUT = 30, TIMEOUT_CODE = "timeout", SSL_HANDSHAKE_CODE = "wantread", SINK_TIMEOUT_CODE = "sink timeout" }
	function s:set_timeout(block, total) self.block_timeout, self.total_timeout = block, total end
	function s:reset_timeout() self.block_timeout, self.total_timeout = self.DEFAULT_BLOCK_TIMEOUT, self.DEFAULT_TOTAL_TIMEOUT end
	function s.table_sink(a, b) local chunks = type(b) == "table" and b or a; return function(c) if c then chunks[#chunks + 1] = c end; return 1 end end
	return s
end
local function new_sha2()
	local M = { calls = 0 }
	function M.sha256(text)
		M.calls = M.calls + 1; local seed = 7
		for i = 1, #text do seed = (seed * 131 + text:byte(i)) % 4294967296 end
		local out = {}; for i = 1, 8 do seed = (seed * 65599 + i * 17) % 4294967296; out[i] = string.format("%08x", seed) end
		return table.concat(out)
	end
	return M
end
local function auth_backend() return { null = {}, decode = function() return { id = "https://a.example/auth", title = "Library", authentication = { { type = "http://opds-spec.org/auth/basic" } } } end } end

describe("net.http", function()
	local Http, fake, socketutil, sha2
	local function setup(extra)
		helper.reset(); fake = helper.fake_http(); socketutil = new_socketutil(); sha2 = new_sha2(); helper.stub("ffi/sha2", sha2); helper.stub("ffi.sha2", sha2)
		for name, value in pairs(extra or {}) do helper.stub(name, value) end; Http = helper.load("net.http", { ["socket.http"] = fake, socketutil = socketutil })
	end
	before_each(function() setup() end)
	after_each(helper.reset)

	it("follows redirects for GET/HEAD, resolves relative/space Locations, limits hops and blocks downgrade", function()
		for _, status in ipairs({ 301, 302, 303, 307, 308 }) do
			fake.routes, fake.requests = {}, {}; fake:on("https://a.example/old", { code = status, headers = { Location = "/new" } }); fake:on("https://a.example/new", { code = 200, body = "new" })
			local ok1, code1, _, _, info1 = Http.request({ url = "https://a.example/old" }); eq(1, ok1, status); eq(200, code1, status); eq("new", info1.body, status); eq(1, info1.redirects, status)
		end
		fake.routes, fake.requests = {}, {}; fake:on("https://a.example/old", { code = 307, headers = { Location = "/new" } }); fake:on("https://a.example/new", { code = 200 })
		local ok2, code2, _, _, info2 = Http.request({ url = "https://a.example/old", method = "HEAD" }); eq(1, ok2); eq(200, code2); eq(1, info2.redirects)
		fake.routes, fake.requests = {}, {}; fake:on("https://a.example/opds", { code = 301, headers = { Location = "/opds/" } }); fake:on("https://a.example/opds/", { code = 302, headers = { Location = "all" } })
		fake:on("https://a.example/opds/all", { code = 302, headers = { Location = "//b.example/feed" } }); fake:on("https://b.example/feed", { code = 200 })
		local _, code3, _, _, info3 = Http.request({ url = "https://a.example/opds" }); eq(200, code3); eq(3, info3.redirects); eq("https://b.example/feed", info3.url)
		fake.routes, fake.requests = {}, {}; fake:on("https://a.example/start", { code = 302, headers = { Location = "/my books/a b.epub" } }); fake:on("https://a.example/my%20books/a%20b.epub", { code = 200, body = "book" })
		local _, code4, _, _, info4 = Http.request({ url = "https://a.example/start" }); eq(200, code4); eq("book", info4.body)
		fake.routes, fake.requests = {}, {}; fake:on(function() return true end, { code = 302, headers = { Location = "/again" } })
		local redirect_ok, redirect_code, headers, _, redirect_info = Http.request({ url = "https://a.example/start" })
		eq(1, redirect_ok); eq(302, redirect_code); eq("/again", headers.location); eq(6, #fake.requests); eq(5, redirect_info.redirects)
		fake.requests = {}; Http.request({ url = "https://a.example/start" }, { max_redirects = 1 }); eq(2, #fake.requests)
		fake.routes, fake.requests = {}, {}; fake:on("https://a.example/start", { code = 302, headers = { Location = "http://a.example/end" } }); fake:on("http://a.example/end", { code = 200 })
		local downgrade_ok, downgrade_code, downgrade_headers = Http.request({ url = "https://a.example/start" })
		eq(1, downgrade_ok); eq(302, downgrade_code); eq("http://a.example/end", downgrade_headers.location); same({ "https://a.example/start" }, { fake.requests[1].url })
		fake.routes, fake.requests = {}, {}; fake:on("https://a.example/start", { code = 302, headers = { Location = "http://a.example/end" } })
		local refused, err, _, _, refused_info = Http.request({ url = "https://a.example/start" }, { https_only = true })
		is_nil(refused); eq(Http.Errors.INSECURE_REDIRECT, err); eq("http://a.example/end", refused_info.url); eq(1, #fake.requests)
		fake.routes, fake.requests = {}, {}; refused, err = Http.request({ url = "http://a.example/start" }, { https_only = true })
		is_nil(refused); eq(Http.Errors.UNSUPPORTED_PROTOCOL, err); eq(0, #fake.requests)
	end)

	it("keeps credentials/custom headers same-origin and strips them cross-origin, with request precedence", function()
		fake:on("https://a.example/start", { code = 302, headers = { Location = "/next" } })
		fake:on("https://a.example/next", { code = 302, headers = { Location = "https://b.example/end" } }); fake:on("https://b.example/end", { code = 200 })
		Http.request({ url = "https://a.example/start", user = "reader", password = "secret",
			headers = { Authorization = "Bearer token", cookie = "session=1", ["PROXY-AUTHORIZATION"] = "Basic abc", Accept = "application/atom+xml" } })
		for i = 1, 2 do
			local hop = fake.requests[i]; eq("reader", hop.user, "hop " .. i); eq("secret", hop.password, "hop " .. i); eq("Bearer token", hop.headers.Authorization, "hop " .. i)
			eq("session=1", hop.headers.cookie, "hop " .. i); eq("Basic abc", hop.headers["PROXY-AUTHORIZATION"], "hop " .. i)
		end
		local cross = fake.requests[3]; is_nil(cross.user); is_nil(cross.password)
		for _, name in ipairs({ "Authorization", "cookie", "PROXY-AUTHORIZATION" }) do is_nil(cross.headers[name], name) end; eq("application/atom+xml", cross.headers.Accept)
		fake.routes, fake.requests = {}, {}; fake:on("https://b.example/book", { code = 200 }); fake:on("https://a.example/book", { code = 200 })
		Http.request({ url = "https://b.example/book", user = "reader", password = "secret" }, { basic_auth_origin = "https://a.example/opds" }); is_nil(fake.requests[1].user)
		Http.request({ url = "https://a.example/book", user = "reader", password = "secret" }, { basic_auth_origin = "https://A.Example:443/opds" }); eq("reader", fake.requests[2].user)
		Http.request({ url = "https://a.example/book", user = "reader", password = "secret" }, { basic_auth_origin = false }); is_nil(fake.requests[3].user)
		Http.setCatalogs({ { url = "https://a.example/opds", headers = { { name = "X-Api-Key", value = "key-a" } } },
			{ url = "https://b.example/opds", headers = { { name = "X-B-Only", value = "key-b" } } } })
		fake.routes, fake.requests = {}, {}; fake:on("https://a.example/opds", { code = 302, headers = { Location = "https://b.example/opds" } }); fake:on("https://b.example/opds", { code = 200 })
		Http.request({ url = "https://a.example/opds", headers = { ["x-api-key"] = "mine" } }); local first, second = fake.requests[1].headers, fake.requests[2].headers
		eq("mine", first["x-api-key"]); is_nil(first["X-Api-Key"]); is_nil(first["X-B-Only"])
		eq("mine", second["x-api-key"]); is_nil(second["X-Api-Key"]); eq("key-b", second["X-B-Only"])
	end)

	it("does not mutate requests, preserves options, enforces allow_host, max_bytes, fresh sinks and cache keys", function()
		fake:on("https://A.Example:8443/start", { code = 302, headers = { Location = "https://B.Example/end" } }); fake:on("https://B.Example/end", { code = 200 })
		local seen = {}
		local request = { url = "https://A.Example:8443/start", method = "HEAD", verify = "peer", cafile = "/ca.pem", headers = { Accept = "text/xml" } }
		local ok, code = Http.request(request, { allow_host = function(host) seen[#seen + 1] = host; return true end })
		eq(1, ok); eq(200, code); eq("https://A.Example:8443/start", request.url); eq("HEAD", request.method); same({ Accept = "text/xml" }, request.headers); is_nil(request.sink)
		for _, hop in ipairs(fake.requests) do eq("HEAD", hop.method); eq("peer", hop.raw.verify); eq("/ca.pem", hop.raw.cafile); is_false(hop.redirect) end; same({ "a.example", "b.example" }, seen)
		fake.routes, fake.requests = {}, {}; fake:on("https://a.example/start", { code = 302, headers = { Location = "https://evil.example/end" } })
		local refused, err = Http.request({ url = "https://a.example/start" }, { allow_host = function(host) return host == "a.example" end })
		is_nil(refused); eq(Http.Errors.HOST_NOT_ALLOWED, err); eq(1, #fake.requests)
		fake.routes, fake.requests = {}, {}; fake:on("https://a.example/big", { code = 200, body = string.rep("x", 20) })
		local big_ok, big_err = Http.request({ url = "https://a.example/big" }, { max_bytes = 10 }); is_nil(big_ok); eq(Http.Errors.TOO_LARGE, big_err)
		fake.routes, fake.requests = {}, {}; fake:on("https://a.example/exact", { code = 200, body = string.rep("x", 10) })
		local exact_ok, exact_code, _, _, exact_info = Http.request({ url = "https://a.example/exact" }, { max_bytes = 10 }); eq(1, exact_ok); eq(200, exact_code); eq(10, #exact_info.body)
		fake.routes, fake.requests = {}, {}; fake:on("https://a.example/start", { code = 302, headers = { Location = "/end" }, body = "moved" }); fake:on("https://a.example/end", { code = 200, body = "payload" })
		local bodies = {}
		local sink_ok, sink_code, _, _, sink_info = Http.request({ url = "https://a.example/start" }, { sink = function()
			local chunks = {}; bodies[#bodies + 1] = chunks; return function(chunk) if chunk then chunks[#chunks + 1] = chunk end; return 1 end
		end })
		eq(1, sink_ok); eq(200, sink_code); eq(2, #bodies); eq("moved", table.concat(bodies[1])); eq("payload", table.concat(bodies[2])); is_nil(sink_info.body)
		local url = "https://a.example/opds"; local key = Http.cacheKey(url, "reader", "secret")
		match("^request%-v2:%x+$", key); eq(key, Http.cacheKey(url, "reader", "secret")); eq(key, Http.cacheKey(url, "reader", "secret", "https://A.Example:443/other"))
		assert.is_not.equals(key, Http.cacheKey(url, "reader", "secret", false)); assert.is_not.equals(Http.cacheKey(url, "ab", "c"), Http.cacheKey(url, "a", "bc"))
		assert.is_not.equals(Http.cacheKey(url), Http.cacheKey(url, ""))
		Http.setCatalogs({ { url = url, headers = { { name = "X-Api-Key", value = "one" } } } }); local with_one = Http.cacheKey(url, "reader", "secret"); assert.is_not.equals(key, with_one)
		Http.setCatalogs({ { url = url, headers = { { name = "X-Api-Key", value = "two" } } } }); local with_two = Http.cacheKey(url, "reader", "secret")
		assert.is_not.equals(with_one, with_two); eq(with_two, Http.cacheKey(url, "reader", "secret"))
	end)

	it("fetches content, rejects Content-Length mismatches and maps errors", function()
		fake:on("https://a.example/feed", { code = 200, body = "<feed/>", headers = { ["Content-Length"] = "7" } })
		local ok, content = Http.fetch("https://a.example/feed"); is_true(ok); eq("<feed/>", content); eq("GET", fake.requests[1].method)
		fake.routes, fake.requests = {}, {}; fake:on("https://a.example/bad", { code = 200, body = "12345", headers = { ["Content-Length"] = "10" } })
		local bad_ok, err = Http.fetch("https://a.example/bad"); is_false(bad_ok); match("Incomplete content", tostring(err))
		for _, case in ipairs({ { "ftp://a.example/feed", nil, "Unsupported protocol", 0 }, { "https://a.example/401", { code = 401 }, "Authentication required" },
			{ "https://a.example/403", { code = 403 }, "Authentication failed" }, { "https://a.example/500", { code = 500 }, "Remote server" }, { "https://a.example/slow", { error = "timeout" }, "timeout" } }) do
			fake.routes, fake.requests = {}, {}; if case[2] then fake:on(case[1], case[2]) end
			local case_ok, case_err = Http.fetch(case[1]); is_false(case_ok, case[1]); match(case[3], tostring(case_err), case[1]); if case[4] then eq(case[4], #fake.requests, case[1]) end
		end
		fake.routes, fake.requests = {}, {}; local net_ok, net_err = Http.fetch("https://a.example/unreachable"); is_false(net_ok); match("Network", tostring(net_err))
	end)

	describe("fetchAuthDocument", function()
		local function lfs_stub(mode)
			local queried = {}
			return { queried = queried, attributes = function(path, field)
				queried[#queried + 1] = path; if field == nil then return mode and { mode = mode } or nil end; if field == "mode" then return mode end
			end }
		end
		it("refuses non-https, cross-origin, malformed addresses and missing CA before any socket", function()
			local no_ca = lfs_stub(nil); setup({ ["libs/libkoreader-lfs"] = no_ca, lfs = no_ca })
			local doc, err = Http.fetchAuthDocument("https://a.example/auth", "https://a.example/opds"); is_nil(doc); assert.is_string(err); eq(0, #fake.requests)
			local with_ca = lfs_stub("file"); setup({ ["libs/libkoreader-lfs"] = with_ca, lfs = with_ca })
			for _, case in ipairs({ { "http://a.example/auth", "https://a.example/opds" }, { "https://b.example/auth", "https://a.example/opds" }, { "https://user@a.example/auth", "https://a.example/opds" },
				{ "https://a.example/auth\n", "https://a.example/opds" }, { "https://a.example\\auth", "https://a.example/opds" }, { "https://a.example/auth", "http://a.example/opds" }, { "not a url", "https://a.example/opds" } }) do
				doc, err = Http.fetchAuthDocument(case[1], case[2]); is_nil(doc, case[1]); assert.is_string(err, case[1])
			end
			eq(0, #fake.requests)
		end)
		it("fetches with verified TLS and no credentials, custom headers or redirects", function()
			local lfs = lfs_stub("file"); setup({ ["libs/libkoreader-lfs"] = lfs, lfs = lfs, rapidjson = auth_backend() })
			Http.setCatalogs({ { url = "https://a.example/opds", headers = { { name = "X-Api-Key", value = "catalog-secret" } } } })
			fake:on("https://a.example/auth", { code = 200, body = "{}", headers = { ["Content-Type"] = "application/opds-authentication+json; charset=utf-8" } })
			local doc, err = Http.fetchAuthDocument("https://a.example/auth", "https://a.example/opds"); is_nil(err); eq("Library", doc.title); eq(1, #fake.requests); local request = fake.requests[1]
			eq("GET", request.method); eq("https://a.example/auth", request.url); is_nil(request.user); is_nil(request.password); is_false(request.redirect)
			eq("application/opds-authentication+json", request.headers.Accept); eq("identity", request.headers["Accept-Encoding"])
			for _, name in ipairs({ "Authorization", "authorization", "Cookie", "cookie", "X-Api-Key", "x-api-key" }) do is_nil(request.headers[name], name) end
			eq("peer", request.raw.verify); assert.is_function(request.raw.create); assert.is_truthy(lfs.queried[1]); eq(lfs.queried[1], request.raw.cafile)
			fake.routes, fake.requests = {}, {}; fake:on("https://a.example/auth", { code = 302, headers = { Location = "https://a.example/other" } })
			fake:on("https://a.example/other", { code = 200, body = "{}", headers = { ["Content-Type"] = "application/opds-authentication+json" } })
			doc, err = Http.fetchAuthDocument("https://a.example/auth", "https://a.example/opds"); is_nil(doc); assert.is_string(err); eq(1, #fake.requests)
		end)
	end)
end)
