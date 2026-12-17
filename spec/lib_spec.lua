local helper = require("helper")
local dkjson = require("dkjson")
local eq, same, is_nil, is_true, is_false, match = assert.equals, assert.same, assert.is_nil, assert.is_true, assert.is_false, assert.matches

local function rapidjson_shim(override)
	local null = setmetatable({}, { __tostring = function() return "rapidjson.null" end })
	local shim = { null = null, decode = function(text)
		local value, _, err = dkjson.decode(text, 1, null); if err then return nil, err end; return value
	end }
	if override then shim.decode = override(shim.decode) end
	return shim
end
local function luajson_shim()
	local null = {}
	return { util = { null = null }, decode = setmetatable({}, { __call = function(_, text)
		local value, _, err = dkjson.decode(text, 1, null); if err then error(err) end; return value
	end }) }
end
local function unavailable(name)
	helper.stub(name, false)
	package.preload[name] = function() error("module '" .. name .. "' not found") end
end

describe("lib", function()
	after_each(helper.reset)
	local function fresh(name, stubs) helper.reset(); return helper.load(name, stubs or {}) end

	it("headers validates token names, reserved framing headers and hostile values", function()
		local H = fresh("lib.headers")
		is_true(H.validate("X-Api-Key", "token")); is_true(H.validate("!#$%&'*+-.^_`|~1", "a\tb"))
		for _, name in ipairs({ "", "Bad Name", " X", "X:Api", "X\n", false, 42 }) do local ok, reason = H.validate(name, "v"); is_false(ok, tostring(name)); eq("name", reason) end
		local ok, reason = H.validate(nil, "v"); is_false(ok); eq("name", reason)
		for _, name in ipairs({ "Host", "accept-encoding", "CONNECTION", "Content-Length", "Keep-Alive", "Proxy-Connection", "TE", "Trailer", "Transfer-Encoding", "Upgrade" }) do
			local valid, res = H.validate(name, "v"); is_false(valid, name); eq("reserved", res, name) end
		for _, value in ipairs({ "", "   ", "a\r\nX-Evil: 1", "a\nb", "a\0b", "a\127b", false, 12 }) do local valid, res = H.validate("X-Ok", value); is_false(valid, tostring(value)); eq("value", res) end
		local vok, vres = H.validate("X-Ok", nil); is_false(vok); eq("value", vres)
	end)

	it("headers parses errors/duplicates, formats/copies, normalizes origins, finds forUrl and applies safely", function()
		local H = fresh("lib.headers")
		same({ { name = "X-One", value = "a" }, { name = "Two", value = "b" } }, H.parse(" X-One : a \r\n\nTwo: b\n"))
		same({}, H.parse("")); same({}, H.parse(nil))
		for _, case in ipairs({ { "no colon here", 1, "format", nil }, { "A: 1\nHost: evil", 2, "reserved", "Host" }, { "Bad Name: x", 1, "name", "Bad Name" },
			{ "A: ok\nB: bad\1value", 2, "value", "B" }, { "X-A: 1\n x-a : 2", 2, "duplicate", "x-a" },
			{ "Authorization: a\nAUTHORIZATION: b", 2, "duplicate", "AUTHORIZATION" } }) do
			local got, line, reason, name = H.parse(case[1]); is_nil(got, case[1]); eq(case[2], line, case[1]); eq(case[3], reason, case[1]); eq(case[4], name, case[1])
		end
		local list = { { name = "A", value = "1" }, { name = "X-B", value = "two" }, { name = 42, value = "ignored" } }
		eq("A: 1\nX-B: two", H.format(list)); eq("", H.format(nil))
		local copy = H.copy(list); same({ list[1], list[2] }, copy); copy[1].value = "changed"; eq("1", list[1].value); is_nil(H.copy(nil))
		for _, case in ipairs({ { "HTTPS://Example.COM/path", "https://example.com:443" }, { "http://Example.com:80/x?y", "http://example.com:80" },
			{ "https://example.com:8443/x", "https://example.com:8443" }, { "https://user:pass@Example.com:443/x", "https://example.com:443" },
			{ "https://[::1]:8443/x", "https://[::1]:8443" }, { "ftp://example.com/x", nil }, { "example.com/x", nil }, { nil, nil } }) do eq(case[2], H.originKey(case[1]), tostring(case[1])) end
		local a_headers = { { name = "X-A", value = "a" } }
		local servers = { { url = "https://other.example/opds", headers = { { name = "X-Other", value = "1" } } },
			{ url = "https://a.example:443/opds", headers = a_headers }, { url = "https://b.example/opds", headers = {} } }
		same(a_headers, H.forUrl(servers, "https://A.EXAMPLE:443/feed"))
		for _, url in ipairs({ "http://a.example/feed", "https://a.example:8443/feed", "https://b.example/feed" }) do is_nil(H.forUrl(servers, url)); is_nil(H.forUrl(nil, url)) end
		local headers = { accept = "request", ["X-Keep"] = "yes" }
		local result = H.apply(headers, { { name = "Accept", value = "custom" }, { name = "x-keep", value = "no" }, { name = "X-New", value = "v" },
			{ name = "Host", value = "evil" }, { name = "X-Bad", value = "line\r\nInjected: 1" } })
		eq(headers, result); same({ accept = "request", ["X-Keep"] = "yes", ["X-New"] = "v" }, result); is_nil(result.Accept or result.Host or result["X-Bad"])
		same({ ["X-A"] = "1" }, H.apply(nil, { { name = "X-A", value = "1" } })); is_nil(H.apply(nil, nil))
		is_nil(H.apply(nil, { { name = "Host", value = "x" } })); local plain = { A = "1" }; eq(plain, H.apply(plain, nil))
	end)

	it("tls matches exact/wildcard names and SANs, refuses non-DNS certs and exposes CA options", function()
		local T = fresh("lib.tls")
		for _, case in ipairs({ { "example.com", "example.com", true }, { "Example.COM.", "example.com", true }, { "*.example.com", "a.example.com", true },
			{ "*.example.com", "A.Example.com.", true }, { "*.example.com", "a.b.example.com", false }, { "*.example.com", "example.com", false },
			{ "*.example.com", ".example.com", false }, { "*.example.com", "badexample.com", false }, { "f*.example.com", "foo.example.com", false },
			{ "*.com", "example.com", false }, { "*.*.example.com", "a.b.example.com", false }, { "", "example.com", false }, { "example.com", "", false },
			{ nil, "example.com", false }, { "example.com", nil, false } }) do
			eq(case[3], T.matches(case[1], case[2]), tostring(case[1]) .. " vs " .. tostring(case[2]))
		end
		local cert = { extensions = function() return { [T.SAN_OID] = { dNSName = { "x.example", "*.example.com" } } } end }
		is_true(T.certificateMatches(cert, "x.example")); is_true(T.certificateMatches(cert, "a.example.com"))
		local ok, why = T.certificateMatches(cert, "evil.example.org"); is_false(ok); match("not valid for", why)
		for _, case in ipairs({ { nil, "no certificate" }, { {}, "no certificate" }, { { extensions = function() error("boom") end }, "no DNS names" },
			{ { extensions = function() return { [T.SAN_OID] = { dNSName = {} } } end }, "no DNS names" } }) do local valid, reason = T.certificateMatches(case[1], "x.example"); is_false(valid); match(case[2], reason) end
		eq("2.5.29.17", T.SAN_OID); eq(60, T.TIMEOUT); assert.is_table(T.DEFAULT_OPTIONS)
		local opts = T.options("/data/ca-bundle.crt"); eq("peer", opts.verify); eq("/data/ca-bundle.crt", opts.cafile); assert.is_function(opts.create)
	end)

	it("archive rejects zip-slip, bad modes, duplicates, collisions and limits", function()
		local A = fresh("lib.archive")
		eq("main.lua", A.entryPath("pkg/main.lua", "pkg")); eq("a/b.lua", A.entryPath("pkg/a/b.lua", "pkg"))
		eq("", A.entryPath("pkg/", "pkg")); eq("dir", A.entryPath("pkg/dir/", "pkg"))
		for _, path in ipairs({ "", "pkg/../evil", "pkg/./x", "pkg//x", "/pkg/x", "pkg\\x", "pkg/x\0y", "other/x", "pkg/" .. string.rep("a", 256),
			string.rep("a", 1025), "pkg/" .. string.rep("a/", 16) .. "f" }) do local rel, err = A.entryPath(path, "pkg"); is_nil(rel, path); assert.is_string(err, path) end
		local entries = { { path = "pkg/", mode = "directory" }, { path = "pkg/main.lua", mode = "file", size = 10 }, { path = "pkg/sub/a.lua", mode = "file", size = 5 } }
		local checked, total = A.validate(entries, "pkg"); eq(15, total); eq(3, #checked); eq("main.lua", checked[2].rel)
		local exact, exact_total = A.validate(entries, "pkg", { max_entries = 3, max_total_size = 15 }); assert.is_table(exact); eq(15, exact_total)
		for _, case in ipairs({ { nil, "empty archive" }, { {}, "empty archive" }, { { { path = "pkg/l", mode = "symlink", size = 0 } }, "not a file or folder" },
			{ { { path = "pkg/x", mode = "file", size = "abc" } }, "bad size" }, { { { path = "pkg", mode = "file", size = 1 } }, "top%-level entry is a file" },
			{ { { path = "pkg/a.txt", mode = "file", size = 1 }, { path = "pkg/A.TXT", mode = "file", size = 1 } }, "duplicate" },
			{ { { path = "pkg/a", mode = "file", size = 1 }, { path = "pkg/a", mode = "file", size = 1 } }, "duplicate" },
			{ { { path = "pkg/a", mode = "file", size = 1 }, { path = "pkg/a/", mode = "directory" } }, "duplicate" },
			{ { { path = "pkg/a", mode = "file", size = 1 }, { path = "pkg/a/b", mode = "file", size = 1 } }, "file used as a folder" },
			{ { { path = "pkg/", mode = "directory" } }, "no files in archive" }, { { { path = "pkg/../../evil", mode = "file", size = 1 } }, "unsafe entry name" },
			{ { { path = "pkg/ok", mode = "file", size = 64 * 1024 * 1024 + 1 } }, "too large" } }) do local bad, err = A.validate(case[1], "pkg"); is_nil(bad, case[2]); match(case[2], tostring(err)) end
		local three = { { path = "pkg/a", mode = "file", size = 1 }, { path = "pkg/b", mode = "file", size = 1 }, { path = "pkg/c", mode = "file", size = 1 } }
		local bad, err = A.validate(three, "pkg", { max_entries = 2 }); is_nil(bad); match("too many entries", err)
		bad, err = A.validate(three, "pkg", { max_total_size = 2 }); is_nil(bad); match("too large", err)
	end)

	it("semver parses strict versions, orders precedence and normalizes", function()
		local S = fresh("lib.semver")
		same({ major = 1, minor = 4, patch = 0, prerelease = { "rc", "1" }, build = { "build", "5" } }, S.parse("  v1.4.0-rc.1+build.5  "))
		same({ major = 1, minor = 2, patch = 3, prerelease = {}, build = {} }, S.parse("V1.2.3"))
		for _, text in ipairs({ "", "1.2", "1.2.3.4", "01.2.3", "1.02.3", "1.2.3-01", "1.2.3-", "1.2.3+", "1.2.3-a..b", "1.2.3-a_b",
			"1234567890.0.0", "vv1.2.3", nil, 12, true }) do is_nil(S.parse(text), tostring(text)) end
		same({ "001" }, S.parse("1.2.3+001").build)
		for _, case in ipairs({ { "1.0.0", "1.0.0", 0 }, { "1.0.0", "1.0.1", -1 }, { "1.2.0", "1.10.0", -1 }, { "2.0.0", "1.9.9", 1 },
			{ "1.0.0-alpha", "1.0.0", -1 }, { "1.0.0-alpha", "1.0.0-alpha.1", -1 }, { "1.0.0-alpha.1", "1.0.0-alpha.beta", -1 },
			{ "1.0.0-alpha.beta", "1.0.0-beta", -1 }, { "1.0.0-beta.2", "1.0.0-beta.11", -1 }, { "1.0.0-rc.1", "1.0.0", -1 },
			{ "1.0.0+one", "1.0.0+two", 0 }, { "v1.0.0", "1.0.0", 0 } }) do eq(case[3], S.compare(case[1], case[2]), case[1] .. " vs " .. case[2]) end
		is_nil(S.compare("1.0.0", "bad")); is_nil(S.compare("bad", "1.0.0")); is_nil(S.compare(nil, "1.0.0"))
		eq("1.2.3-rc.1+build.7", S.normalize(" v1.2.3-rc.1+build.7 ")); eq("1.2.3+b", S.normalize("1.2.3+b")); is_nil(S.normalize("bad"))
	end)

	it("uri_template expands RFC 6570, lists variables and maps search templates", function()
		local U = fresh("lib.uri_template")
		for _, case in ipairs({ { "{var}", { var = "hello world" }, "hello%20world" }, { "/search{?query,author}", { query = "a b", author = "c/d" }, "/search?query=a%20b&author=c%2Fd" },
			{ "{+path}", { path = "/a%20b?x=1" }, "/a%20b?x=1" }, { "{#frag}", { frag = "/a b" }, "#/a%20b" }, { "{.x,y}", { x = "a", y = "b" }, ".a.b" },
			{ "{/x,y}", { x = "a", y = "b" }, "/a/b" }, { "{;x,y}", { x = "1", y = "2" }, ";x=1;y=2" }, { "{;empty}", { empty = "" }, ";empty" },
			{ "{?x,y}", { x = "1", y = "2" }, "?x=1&y=2" }, { "{?empty}", { empty = "" }, "?empty=" }, { "/s{?x}{&y}", { x = "1", y = "2" }, "/s?x=1&y=2" },
			{ "/s{?q,page}", { q = "x" }, "/s?q=x" }, { "/s{?q,page}", {}, "/s" }, { "/p{/page}", { page = 3 }, "/p/3" },
			{ "/{query:3}", { query = "abcdef" }, "/abcdef" }, { "/{q*}", { q = "a b" }, "/a%20b" } }) do eq(case[3], U.expand(case[1], case[2]), case[1]) end
		same({ "query", "page", "frag" }, U.variables("/a{?query,page}{#query,frag}")); same({ "q", "list" }, U.variables("{?q:3,list*}"))
		is_true(U.isTemplated("/x{var}")); is_false(U.isTemplated("/x?y=1")); is_false(U.isTemplated("{unclosed")); is_false(U.isTemplated(nil))
		for _, case in ipairs({ { "/search{?query}", "/search?query=%s" }, { "/s{?searchTerms,page}", "/s?searchTerms=%s" }, { "/s{?page,query}", "/s?query=%s" },
			{ "/s{/keywords}", "/s/%s" }, { "/s{?a,b}", nil }, { "/search?q=fixed", nil }, { nil, nil } }) do eq(case[2], U.toSearchUrl(case[1]), tostring(case[1])) end
	end)

	it("json decodes with all backends, handles null/BOM/depth and missing decoder", function()
		local J
		for _, backend in ipairs({ { name = "rapidjson", setup = function() unavailable("json"); helper.stub("rapidjson", rapidjson_shim()) end },
			{ name = "json", setup = function() unavailable("rapidjson"); helper.stub("json", luajson_shim()) end } }) do
			helper.reset(); backend.setup(); J = helper.load("lib.json")
			local value, err = J.decode('{"title":"Feed","count":3,"ok":true,"tags":["a","b"]}')
			is_nil(err, backend.name); same({ title = "Feed", count = 3, ok = true, tags = { "a", "b" } }, value)
			value = J.decode('{"a":null,"b":{"c":null,"d":1},"links":[null,{"href":"/a"},null,{"href":"/b"}]}')
			same({ b = { d = 1 }, links = { { href = "/a" }, { href = "/b" } } }, value); eq(2, #value.links)
			same({ a = 1 }, J.decode('\239\187\191{"a":1}'))
			for _, text in ipairs({ "", " \n", "\239\187\191", "{bad", "null" }) do local bad, reason = J.decode(text); is_nil(bad, string.format("%q", text)); assert.is_string(reason) end
			local bad, reason = J.decode(nil); is_nil(bad); assert.is_string(reason)
		end
		helper.reset(); local used
		helper.stub("rapidjson", rapidjson_shim(function(decode) return function(text) used = true; return decode(text) end end))
		helper.stub("json", luajson_shim()); J = helper.load("lib.json"); same({ a = 1 }, J.decode('{"a":1}')); is_true(used)
		helper.reset(); unavailable("json"); helper.stub("rapidjson", rapidjson_shim()); J = helper.load("lib.json")
		local value, err = J.decode(string.rep("[", 300) .. string.rep("]", 300)); is_nil(value); assert.is_string(err)
		helper.reset(); unavailable("rapidjson"); unavailable("json"); J = helper.load("lib.json")
		value, err = J.decode('{"a":1}'); is_nil(value); match("no JSON decoder", err)
	end)

	it("url builds absolute/search URLs, extracts filenames and classifies links", function()
		local URL = fresh("lib.url")
		eq("https://a.example/opds/item.epub", URL.buildAbsolute("https://a.example/opds/feed", "item.epub")); eq("https://a.example/root", URL.buildAbsolute("https://a.example/opds/feed", "/root"))
		eq("https://b.example/x", URL.buildAbsolute("https://a.example/opds/feed", "//b.example/x")); eq("http://c.example/x", URL.buildAbsolute("https://a.example/opds/feed", "http://c.example/x"))
		eq("My Book.epub", URL.extractFilename("https://a.example/books/My%20Book.epub?token=1#frag")); eq("book.epub", URL.extractFilename("book.epub"))
		eq("My Book.epub", URL.parseContentDisposition('attachment; filename="My%20Book.epub"')); eq("plain.epub", URL.parseContentDisposition("attachment; filename=plain.epub; size=1"))
		is_nil(URL.parseContentDisposition("inline")); is_nil(URL.parseContentDisposition(nil))
		eq("https://a.example/x", URL.stripFragment("https://a.example/x#frag")); eq("https://a.example/x", URL.stripFragment("https://a.example/x")); is_nil(URL.stripFragment(nil))
		is_true(URL.isSearchable("https://a.example/search?q=%s")); is_false(URL.isSearchable("https://a.example/feed")); is_false(URL.isSearchable(nil))
		eq("https://a.example/search?q=a%20b", URL.buildSearchUrl("https://a.example/search?q={searchTerms}", "a%20b"))
		eq("https://a.example/search?q=100%25&x=1", URL.buildSearchUrl("https://a.example/search?q=%s&x=1", "100%25"))
		eq("https://a.example/s/a%20b?q=a%20b", URL.buildSearchUrl("https://a.example/s/{searchTerms}?q=%s", "a%20b"))
		is_nil(URL.buildSearchUrl(nil, "q")); is_nil(URL.buildSearchUrl("x?q=%s", nil))
		local rels, catalog = { subsection = true }, "application/atom%+xml"
		is_true(URL.isCatalogNavigationLink({ type = "application/atom+xml;profile=opds-catalog", rel = "subsection" }, catalog, rels)); is_true(URL.isCatalogNavigationLink({ type = "application/atom+xml" }, catalog, rels))
		is_false(URL.isCatalogNavigationLink({ type = "application/atom+xml", rel = "http://opds-spec.org/facet" }, catalog, rels))
		is_false(URL.isCatalogNavigationLink({ type = "application/pdf", rel = "subsection" }, catalog, rels)); is_false(URL.isCatalogNavigationLink({}, catalog, rels))
		local pattern = "^http://opds%-spec%.org/acquisition"
		assert.is_truthy(URL.isAcquisitionLink({ rel = "http://opds-spec.org/acquisition/open-access" }, pattern))
		assert.is_falsy(URL.isAcquisitionLink({ rel = "http://opds-spec.org/image" }, pattern)); assert.is_falsy(URL.isAcquisitionLink({}, pattern))
	end)

	local VALID = [[{ "id": "https://catalog.example/auth", "title": "Library", "description": "",
		"authentication": [ {"type": "http://opds-spec.org/auth/basic", "labels": {"login": "Card", "password": "PIN"}},
			{"type": "http://opds-spec.org/auth/oauth/password", "links": [{"rel": "authenticate", "href": "https://other.example/token"}]} ] }]]
	local function auth_doc() return fresh("lib.auth_document", { rapidjson = rapidjson_shim() }) end

	it("auth_document parses declared/identified documents and refuses malformed, oversize or malformed-flow bodies", function()
		local D = auth_doc()
		local doc, declared = D.parse(VALID, "Application/Opds-Authentication+Json; charset=utf-8")
		is_true(declared); eq("Library", doc.title); eq("", doc.description); eq(2, #doc.flows)
		same({ type = "http://opds-spec.org/auth/basic", login = "Card", password = "PIN" }, doc.flows[1])
		eq("http://opds-spec.org/auth/oauth/password", doc.flows[2].type); is_nil(doc.flows[2].links); is_nil(doc.id)
		doc, declared = D.parse(VALID, "application/json"); is_true(declared); eq("Library", doc.title)
		local catalog, identified = D.parse('{"metadata":{"title":"Books"},"navigation":[]}', "application/opds+json"); is_nil(catalog); is_false(identified)
		local page, page_identified = D.parse("<html></html>", "text/html"); is_nil(page); is_false(page_identified)
		local bom, bom_identified = D.parse('\239\187\191{"id":"https://catalog.example/auth","title":"Library","authentication":[{"type":"http://opds-spec.org/auth/basic"}]}', "application/json")
		is_true(bom_identified); eq("Library", bom.title)
		local parsed, is_declared, err = D.parse("{bad", D.TYPE); is_nil(parsed); is_true(is_declared); match("Invalid OPDS", err)
		parsed, is_declared, err = D.parse(string.rep(" ", D.MAX_BYTES + 1), D.TYPE); is_nil(parsed); is_true(is_declared); match("too large", err)
		for _, body in ipairs({ '{"id":"https://catalog.example/auth","title":"Library","authentication":[{"type":"http://opds-spec.org/auth/basic"},42]}',
			'{"id":"not-a-url","title":"Library","authentication":[{"type":"http://opds-spec.org/auth/basic"}]}',
			'{"id":"https://catalog.example/auth","title":"   ","authentication":[{"type":"http://opds-spec.org/auth/basic"}]}',
			'{"id":"https://catalog.example/auth","title":"Library","description":"bad\\u0001desc","authentication":[{"type":"http://opds-spec.org/auth/basic"}]}',
			'{"id":"https://catalog.example/auth","title":"Library","authentication":[]}' }) do
			local body_doc, body_declared, reason = D.parse(body, D.TYPE); is_nil(body_doc, body); is_true(body_declared, body); match("Invalid OPDS", reason)
		end
		local flows = {}; for i = 1, 17 do flows[i] = '{"type":"http://opds-spec.org/auth/basic"}' end
		parsed, is_declared = D.parse('{"id":"https://catalog.example/auth","title":"Library","authentication":[' .. table.concat(flows, ",") .. "]}", D.TYPE)
		is_nil(parsed); is_true(is_declared)
		local nice = D.parse('{"id":"https://catalog.example/auth","title":"Library","authentication":[{"type":"http://opds-spec.org/auth/basic",'
			.. '"labels":{"login":"   ","password":"' .. string.rep("x", 81) .. '"}}]}', D.TYPE)
		assert.is_table(nice); is_nil(nice.flows[1].login); is_nil(nice.flows[1].password)
	end)

	it("auth_document describes flows and finds feed/header links safely", function()
		local D = auth_doc()
		local described = D.describe(D.parse(VALID, D.TYPE))
		match("Library", described); match("Card", described); match("PIN", described); match("OAuth login is not supported", described)
		match("not permission to send credentials", described); is_nil(described:find("other.example", 1, true))
		local text = D.describe(D.parse('{"id":"https://catalog.example/auth","title":"Lib","description":"Details","authentication":['
			.. '{"type":"http://opds-spec.org/auth/basic"},{"type":"http://opds-spec.org/auth/unsupported"}]}', D.TYPE))
		match("Details", text); match("Username", text); match("Password", text); match("Unsupported authentication method: http://opds%-spec%.org/auth/unsupported", text)
		local links = { { href = "/auth", rel = { D.REL }, type = D.TYPE } }
		eq("/auth", D.feedLink({ links = links })); eq("/auth", D.feedLink({ feed = { links = links } }))
		eq("/auth", D.feedLink({ feed = { link = { href = "/auth", rel = "alternate " .. D.REL, type = D.TYPE .. "; charset=utf-8" } } }))
		is_nil(D.feedLink({ links = { { href = "/template", rel = D.REL, type = D.TYPE, templated = true },
			{ href = "/other", rel = "alternate", type = D.TYPE }, { href = "/auth", rel = D.REL, type = "text/html" } } }))
		eq("/ok", D.feedLink({ links = { { href = "/auth", rel = D.REL, type = "text/html" }, { href = "/ok", rel = D.REL, type = D.TYPE } } })); is_nil(D.feedLink({}))
		local header = '<other>; title="semi; comma, \\"quoted\\""; rel=preload, </auth,a>; TYPE="application/opds-authentication+json"; REL="alternate http://opds-spec.org/auth/document"'
		eq("/auth,a", D.headerLink(header)); eq("/auth", D.headerLink('</auth>; rel="http://opds-spec.org/auth/document"; type=application/opds-authentication+json'))
		is_nil(D.headerLink('</auth>; rel="http://opds-spec.org/auth/document"; type="text/html"')); is_nil(D.headerLink('</auth>; rel="unrelated"; type="' .. D.TYPE .. '"'))
		is_nil(D.headerLink('</auth>; rel="' .. D.REL .. '"; title="unterminated')); is_nil(D.headerLink(string.rep("x", 16385))); is_nil(D.headerLink(nil))
	end)
end)
