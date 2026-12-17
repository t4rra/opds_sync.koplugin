local helper = require("helper")
local dkjson = require("dkjson")
local eq, same, is_nil, is_true, is_false, match = assert.equals, assert.same, assert.is_nil, assert.is_true, assert.is_false, assert.matches

describe("feed", function()
	after_each(helper.reset)
	local function fresh(name, stubs) helper.reset(); return helper.load(name, stubs or {}) end

	it("parser detects formats, tags/prunes OPDS2 and raises clear errors", function()
		local atom_inputs, null = {}, {}
		local Parser = fresh("feed.parser", { ["lib.json"] = { decode = function(text)
			if text:sub(1, 3) == "\239\187\191" then text = text:sub(4) end
			local v, _, err = dkjson.decode(text, 1, null); return err and nil or v, err
		end }, ["feed.atom"] = { parse = function(a, b)
			local text = b ~= nil and b or a; atom_inputs[#atom_inputs + 1] = text; return { feed = { title = "Atom" }, atom_input = text }
		end } })
		for _, c in ipairs({ { '{"metadata":{}}', nil, Parser.OPDS2 }, { "[1]", nil, Parser.OPDS2 }, { "<feed/>", nil, Parser.ATOM },
			{ "\239\187\191 \n {\"a\":1}", nil, Parser.OPDS2 }, { "\239\187\191\n<feed/>", nil, Parser.ATOM }, { "{}", "application/atom+xml", Parser.OPDS2 },
			{ "<feed/>", "application/opds+json", Parser.ATOM }, { "", "application/opds+json; charset=utf-8", Parser.OPDS2 }, { "", nil, Parser.ATOM } }) do
			eq(c[3], Parser.detectFormat(c[1], c[2]), c[1])
		end
		local feed = Parser.parse([[{"metadata":{"title":"Cat"},"readingOrder":[1],"toc":[2],
			"publications":[{"metadata":{"title":"B"},"readingOrder":[1],"resources":[2],"toc":[3],"landmarks":[4],"pageList":[5]}],
			"groups":[{"publications":[{"metadata":{"title":"G"},"resources":[1],"pageList":[2]}]}]}]], "text/plain")
		eq(Parser.OPDS2, feed[Parser.FORMAT_KEY]); is_true(Parser.isOpds2(feed)); is_nil(feed.readingOrder or feed.toc)
		local pub, gp = feed.publications[1], feed.groups[1].publications[1]
		for _, key in ipairs({ "readingOrder", "resources", "toc", "landmarks", "pageList" }) do is_nil(pub[key], key) end
		same({ "Cat", "B", "G" }, { feed.metadata.title, pub.metadata.title, gp.metadata.title }); is_nil(gp.resources or gp.pageList)
		is_nil(Parser.parse('{"metadata":{"title":"S"},"readingOrder":[1]}').readingOrder); eq("T", Parser.parse('\239\187\191{"metadata":{"title":"T"}}').metadata.title)
		local atom = Parser.parse("\239\187\191<feed><title>Atom</title></feed>"); is_false(Parser.isOpds2(atom) or Parser.isOpds2(nil) or Parser.isOpds2({})); eq("<feed><title>Atom</title></feed>", atom_inputs[1])
		for _, case in ipairs({ { '{"metadata":', "Cannot read the OPDS 2.0 feed" }, { "[1, 2]", "not a JSON object" } }) do
			local ok, err = pcall(Parser.parse, case[1]); is_false(ok); match(case[2], err)
		end
		local ok, err = pcall(Parser.parse, "true", "application/json"); is_false(ok); match("not a JSON object", err)
	end)

	it("entry parses titles, authors, details, dates/bounds, series precedence and Kavita/PSE info", function()
		local Entry = fresh("feed.entry")
		local function series(e) return { Entry.parseEntrySeries(e) } end
		local function index(raw) return select(2, Entry.parseEntrySeries({ ["dc:series"] = "Dune", ["dc:series_index"] = raw })) end
		same({ "Dune", "Div Title", "Unknown", "Untitled" }, { Entry.parseEntryTitle("Dune"), Entry.parseEntryTitle({ type = "xhtml", div = "Div Title" }),
			Entry.parseEntryTitle({}), Entry.parseEntryTitle({ type = "xhtml", div = "" }, "Untitled") })
		same({ "Ann, Bob, Cy", "Ann, Cy", "Ann, Bob", nil, nil }, { Entry.parseEntryAuthor({ { name = "Ann" }, { name = "Bob" }, { name = "Cy" } }),
			Entry.parseEntryAuthor({ { name = "Ann" }, { uri = "x" }, "junk", { name = {} }, { name = "Cy" } }),
			Entry.parseEntryAuthor({ name = { "Ann", "Bob" } }), Entry.parseEntryAuthor(nil, "Unknown Author"), Entry.parseEntryAuthor("Ann") })
		local p, d, l = Entry.parseEntryDetails({ ["dcterms:publisher"] = " Allen & Unwin ", ["dcterms:issued"] = "1937-09-21T00:00:00+00:00", ["dcterms:language"] = "eng" })
		same({ "Allen & Unwin", "1937-09-21", "eng", "1937-09-21", nil, 12, 9007199254740991 },
			{ p, d, l, Entry.formatDate(" 1937-09-21T00:00:00Z "), Entry.formatDate("   "), Entry.pageNumber("12"), Entry.pageNumber(9007199254740991) })
		for _, v in ipairs({ 0, -1, 1.5, "many", math.huge, true, 9007199254740992, nil }) do is_nil(Entry.pageNumber(v), tostring(v)) end
		local e = { ["dc:series"] = "DC", ["dc:series_index"] = "1", ["dc:seriesPosition"] = "9",
			meta = { { property = "belongs-to-collection", id = "s", ["#text"] = "Meta" }, { property = "group-position", refines = "#s", ["#text"] = "2" } },
			content = "SERIES: Content [3]<br />Text", summary = "SERIES: Summary [4]" }
		same({ "DC", "1" }, series(e)); e["dc:series"], e["dc:seriesPosition"] = nil, nil; same({ "Meta", "2" }, series(e)); e.meta = nil; same({ "Content", "3" }, series(e))
		e.content = nil; same({ "Summary", "4" }, series(e)); same({ "Dune", "9" }, series({ meta = { { property = "belongs-to-collection", id = "second", ["#text"] = "Dune" },
			{ property = "group-position", refines = "second", ["#text"] = "9" } } }))
		same({ "Dune", "3" }, series({ content = '<div>RATING: ****<br/>TAGS: Sci-Fi<br/>SERIES: Dune [3]' })); same({}, series({ content = "a<br />b<br />c<br />SERIES: Dune [3]" }))
		same({ "Dune [Book]", "3" }, series({ content = "SERIES: Dune [Book] [3]" })); same({ "Dune", "4" }, series({ content = "SERIES: [3]", summary = "SERIES: Dune [4]" }))
		for _, c in ipairs({ { "20.0", "20" }, { "3.50", "3.5" }, { "3.", "3" }, { "2a", "2a" } }) do eq(c[2], index(c[1]), c[1]) end
		is_nil(index("   ") or index({}))
		same({ base = "https://library.example:8443/proxy", api_key = "secret", chapter = "42" },
			Entry.parseKavitaStream("https://library.example:8443/proxy/api/opds/secret/image?chapterId=42&pageNumber={pageNumber}"))
		for _, url in ipairs({ "/api/opds/secret/image?chapterId=42", "ftp://library.example/api/opds/secret/image?chapterId=42",
			"https://library.example/api/opds/secret/image?chapterId=abc", "https://library.example/stream?next=/api/opds/secret/image?chapterId=42" }) do is_nil(Entry.parseKavitaStream(url), url) end
		local bad, err = Entry.parseKavitaStream("https://library.example/api/opds/secret%0A/image?chapterId=42"); same({ nil, "Invalid Kavita API key" }, { bad, err })
		local href = "https://library.example/api/opds/secret/image?chapterId=42&pageNumber={pageNumber}"
		for _, c in ipairs({ { 0, 1 }, { 1, 2 }, { 6, 7 }, { 7, 7 }, { 99, 7 } }) do
			same({ 7, c[2] }, { Entry.extractPSEStreamInfo({ href = href, ["pse:count"] = "7", ["pse:lastRead"] = tostring(c[1]) }) })
		end
		local link, base = { href = "image?chapterId=42", ["pse:count"] = "7", ["pse:lastRead"] = "3" }, "https://library.example/proxy/api/opds/secret/"
		same({ 4, 3 }, { select(2, Entry.extractPSEStreamInfo(link, base .. link.href)), select(2, Entry.extractPSEStreamInfo(link, base .. "image?chapterId=bad")) })
		same({ 12, 12 }, { Entry.extractPSEStreamInfo({ ["pse:count"] = "12", ["pse:lastRead"] = "99" }) })
		same({ 12, nil }, { Entry.extractPSEStreamInfo({ ["pse:count"] = "12", ["pse:lastRead"] = "0" }) })
		for _, v in ipairs({ -1, 1.5, "invalid", math.huge }) do is_nil(select(2, Entry.extractPSEStreamInfo({ ["pse:count"] = 12, ["pse:lastRead"] = v }))) end
		for _, v in ipairs({ 0, -1, 1.5, math.huge, "many" }) do is_nil(Entry.extractPSEStreamInfo({ ["pse:count"] = v })) end; is_nil(Entry.extractPSEStreamInfo({ ["pse:lastRead"] = 3 }))
	end)

	it("entry converts descriptions and builds metadata without mutating entries", function()
		local Entry = fresh("feed.entry")
		local content = '<div xmlns="http://www.w3.org/1999/xhtml">RATING: ****<br />TAGS: Sci-Fi'
			.. "<br />SERIES: Dune [3.00]<br /><p>Arrakis &amp; <em>spice</em>.</p></div>"
		local entry = { content = content, series = "Dune", series_index = "3" }
		eq("RATING: ****\nTAGS: Sci-Fi\n\tArrakis & spice.", Entry.getDescription(entry)); eq(content, entry.content)
		eq("A cat and a mouse.", Entry.getDescription({ content = "<div>SERIES: Tom &amp; Jerry [2.50]<br>A cat and a mouse.</div>", series = "Tom & Jerry", series_index = "2.5" }))
		same({ "", "Hello World", "" }, { Entry.getDescription({ content = "SERIES: Dune", series = "Dune" }),
			Entry.getDescription({ content = "<p>Hello <b>World</b></p>" }), Entry.getDescription({}) })
		for _, kept in ipairs({ { content = "SERIES: Dune [3]", series = "Other", series_index = "3" }, { content = "SERIES: Dune [3]", series = "Dune", series_index = "4" },
			{ content = "A story about SERIES: Dune [3]", series = "Dune", series_index = "3" }, { content = "SERIES: Dune [3]<em> is prose.</em>", series = "Dune", series_index = "3" } }) do
			eq(kept.content:find("<em>", 1, true) and "SERIES: Dune [3] is prose." or kept.content, Entry.getDescription(kept))
		end
		same({}, Entry.getMetadata(nil)); same({}, Entry.getMetadata({ title = "Unknown", author = "  " }))
		same({ title = "Dune", authors = "Frank Herbert", series = "Dune Chronicles", series_index = 20, language = "en", description = "A desert planet." },
			Entry.getMetadata({ title = "Dune", author = "Frank Herbert", series = "Dune Chronicles", series_index = " 20.0 ", language = "en", content = "SERIES: Dune Chronicles [20.0]<br />A desert planet." }))
		same({ series_index = "2a" }, Entry.getMetadata({ series_index = " 2a " }))
	end)

	it("catalog validates URLs, builds root entries/items, edits defaults/checkpoints and deletes/finds", function()
		local Catalog = fresh("catalog")
		local function numbered(menu) for i, e in ipairs(menu) do e.idx = i end; return menu end
		local function fields(o)
			local v = { "Shelf", "https://example.org/opds", "", "" }
			for i, value in pairs(o or {}) do v[i] = value end; return v
		end
		for _, c in ipairs({ { "https://a.opds/x", "https://a.opds/x" }, { "localhost:8080/opds", "http://localhost:8080/opds" }, { "http://calibre_web:8083/opds", "http://calibre_web:8083/opds" },
			{ "[::1]:8083/opds", "http://[::1]:8083/opds" }, { "HTTP://Example.org/OPDS", "http://Example.org/OPDS" }, { "  https://a.opds/x \n", "https://a.opds/x" } }) do same({ true, c[2] }, { Catalog.validateUrl(c[1]) }, c[1]) end
		for _, c in ipairs({ { "", "URL cannot be empty" }, { "ftp://a.opds/x", "Only HTTP and HTTPS protocols are supported" }, { "http://", "Missing hostname" },
			{ "http://exa mple.org/x", "Invalid hostname format" }, { "http://fe80::1/x", "Invalid hostname format" }, { "http://a.opds:65536/x", "Invalid port" } }) do same({ false, c[2] }, { Catalog.validateUrl(c[1]) }, c[1]) end
		local Localized = fresh("catalog", { gettext = function(text) return "<" .. text .. ">" end }); eq("<URL cannot be empty>", select(2, Localized.validateUrl(""))); Catalog = fresh("catalog")
		local headers = { { name = "X-Api-Key", value = "k" } }
		local entry = Catalog.buildRootEntry({ title = "Lib", url = "https://e.org/search?q=%s", username = "ann", password = "pw", raw_names = true, headers = headers, sync = true, mirror = true, stream_sync = true })
		same({ "\u{f46a} \u{f2c0}", "Lib", "ann", "pw" }, { entry.mandatory, entry.text, entry.username, entry.password }); same(headers, entry.headers)
		is_true(entry.raw_names and entry.sync and entry.mirror and entry.stream_sync and entry.searchable)
		same({ "", false, "\u{f46a} " }, { Catalog.buildRootEntry({ title = "Bare", url = "http://x/opds" }).mandatory,
			Catalog.buildRootEntry({ title = "B", url = "https://x/a%20b" }).searchable, Catalog.buildRootEntry({ title = "M", url = "u", mirror = true }).mandatory })
		local menu = Catalog.rootItems({ { title = "A", url = "http://a.opds" }, { title = "B", url = "http://b.opds" } }, { {}, {}, {} })
		same({ "Downloads", "A", "B", 3 }, { menu[1].text, menu[2].text, menu[3].text, menu[1].mandatory })
		local servers = {}; menu = numbered(Catalog.rootItems(servers, {}))
		local idx, itemnumber, refresh = Catalog.edit(servers, menu, fields({ "New", "example.org/opds", "me", "secret", true, true, headers, true, true }))
		same({ 2, 2, true }, { idx, itemnumber, refresh }); same({ "http://example.org/opds", "me", "secret" }, { servers[1].url, servers[1].username, servers[1].password })
		is_true(servers[1].raw_names and servers[1].sync and servers[1].stream_sync and servers[1].mirror); headers[1].value = "changed"; same({ "k", menu[2] }, { servers[1].headers[1].value, Catalog.buildRootEntry(servers[1]) })
		local a, b = { title = "A", url = "http://a.opds" }, { title = "B", url = "http://b.opds", username = "old", password = "oldpw", sync = true, is_default = true,
			last_download = "http://b.opds/book/9", headers = { { name = "X-Old", value = "1" } } }
		servers = { a, b, { title = "C", url = "http://c.opds" } }; menu = numbered(Catalog.rootItems(servers, {}))
		idx, itemnumber, refresh = Catalog.edit(servers, menu, fields({ "B renamed", "b.opds", "", "", nil, nil, {} }), menu[3])
		same({ 3, -1, true }, { idx, itemnumber, refresh }); same({ "B renamed", "http://b.opds" }, { servers[2].title, servers[2].url })
		is_nil(servers[2].username or servers[2].password or servers[2].sync or servers[2].headers); same({ true, "http://b.opds/book/9", "B renamed", "" }, { servers[2].is_default, servers[2].last_download, menu[3].text, menu[3].mandatory })
		Catalog.edit(servers, menu, fields({ "B moved", "https://moved.opds" }), menu[3]); is_nil(servers[2].last_download); is_true(servers[2].is_default)
		is_false(select(3, Catalog.edit(servers, menu, fields(), menu[2], true))); is_nil(servers[1].is_default)
		servers = { { title = "A", url = "http://a.example/opds" }, { title = "B", url = "http://b.example/opds" }, { title = "C", url = "http://c.example/opds" } }
		menu = numbered(Catalog.rootItems(servers, {})); same(menu, Catalog.delete(servers, menu, menu[3])); same({ "A", "C", "Downloads", "A", "C" }, { servers[1].title, servers[2].title, menu[1].text, menu[2].text, menu[3].text })
		local first = { title = "Same", url = "http://same.example/opds" }; local found, index = Catalog.findByUrl({ first, { title = "Same", url = "http://same.example/opds" } }, "http://same.example/opds")
		same({ first, 1 }, { found, index }); is_nil(Catalog.findByUrl({ first }, "http://same.example/opds/")); Catalog.updateField(first, "sync", true); is_true(first.sync)
		local x, y, z = { sync = true }, {}, {}; x.is_default, y.is_default = true, true; same({ x, 1 }, { Catalog.findDefault({ x, y, z }) })
		Catalog.setDefault({ x, y, z }, z); same({ nil, nil, true }, { x.is_default, y.is_default, z.is_default }); Catalog.setDefault({ x, y, z }, nil); is_nil(z.is_default)
		local enabled = Catalog.getSyncEnabledCatalogs({ x, { title = "B" }, { title = "C", mirror = true } }); same({ true, "C" }, { enabled[1].sync, enabled[2].title }); same({}, Catalog.getSyncEnabledCatalogs({ { title = "B" } }))
	end)

	it("opds2 maps localized publications, acquisitions, images, facets, groups and shelves", function()
		local BASE, ACQ = "https://library.example.org/opds2/catalog?page=2", "http://opds-spec.org/acquisition"; local Mapper, osd_template
		local function registry()
			local m = { ["application/epub+zip"] = "epub", ["application/pdf"] = "pdf", ["application/x-cbz"] = "cbz", ["application/vnd.comicbook+zip"] = "cbz" }
			return { mimeToExt = function(_, mime) return m[mime] end, hasProvider = function(_, file, mime)
				if mime then return m[mime] ~= nil end; local ext = type(file) == "string" and file:match("%.([^./]+)$"); return ext == "epub" or ext == "pdf" or ext == "cbz"
			end }
		end
		local function context(o)
			local c = { catalog_type = "application/atom%+xml", search_type = "application/opensearchdescription%+xml", search_template_type = "application/atom%+xml",
				acquisition_rel = "^http://opds%-spec%.org/acquisition", borrow_rel = ACQ .. "/borrow", stream_rel = "http://vaemendis.net/opds-pse/stream",
				facet_rel = "http://opds-spec.org/facet", catalog_rel = { subsection = true }, image_rel = { ["http://opds-spec.org/image"] = true },
				thumbnail_rel = { ["http://opds-spec.org/image/thumbnail"] = true }, sync = false, prefer_large_covers = false, navigation_thumbnails = false }
			for k, v in pairs(o or {}) do c[k] = v end; return c
		end
		local function titles(items) local out = {} for i, item in ipairs(items) do out[i] = item.text end; return out end
		helper.reset(); osd_template = "/opds/search?q=%s"; helper.stub("document/documentregistry", registry()); helper.stub("feed.fetch", { getSearchTemplate = function() return osd_template end }); Mapper = helper.load("feed.opds2")
		local catalog = { metadata = { title = "Catalog" }, links = { { rel = "self", href = "/opds2/catalog?page=2", type = "application/opds+json" },
				{ rel = { "next", "http://example.org/rel/other" }, href = "?page=3" }, { rel = "search", href = "/search{?query}", type = "application/opds+json", templated = true } },
			navigation = { { href = "/new", title = { en = "New", fr = "Nouveau" } }, { rel = "self", href = "/self", title = "Self" }, { href = "", title = "Broken" } },
			publications = {
				{ metadata = { title = { en = "Dune", fr = "Dune FR" }, author = { { name = { en = "Frank Herbert", fr = "Frank H" } } }, publisher = { { name = { en = "Ace" } }, "Orbit" },
					language = { "en", "fr", 3 }, published = "1965-08-01T00:00:00Z", description = { en = "<p>Desert.</p>", fr = "<p>Planete.</p>" }, belongsTo = { series = { name = "Dune Chronicles", position = 2.5 } } },
					links = { { rel = ACQ .. "/borrow", href = "/borrow/1" }, { rel = ACQ, href = "/files/1.epub", type = "application/epub+zip", title = { en = "EPUB", fr = "EPUB FR" } },
						{ rel = ACQ, href = "/adept/1", type = "application/vnd.adobe.acsm+zip", properties = { indirectAcquisition = { { type = "application/epub+zip" } } } },
						{ rel = "alternate", href = "/alt", type = "application/epub+zip" }, { rel = ACQ, href = "/files/1.cbz", type = "application/vnd.comicbook+zip", title = "Comic" }, { rel = ACQ, href = "/web", type = "text/html" } },
					images = { { href = "/img/small.jpg", rel = "http://opds-spec.org/thumbnail", width = 100, height = 100 }, { href = "/img/large.jpg", rel = "http://opds-spec.org/image", width = 600, height = 900 }, { href = "/img/mid.jpg", width = 300, height = 400 } } },
				{ metadata = { title = { fr = "Seulement" } }, links = {} }, { metadata = { author = "Cee Contributor", belongsTo = { collection = { name = { en = "Saga" }, position = 3 } } } } } }
		local items, facets, search_url = Mapper.map(catalog, BASE, context({ language = "fr_FR" }))
		same({ "Nouveau", "Dune FR - Frank H", "Seulement", "Unknown - Cee Contributor" }, titles(items))
		same({ self = "https://library.example.org/opds2/catalog?page=2", next = "https://library.example.org/opds2/catalog?page=3", ["http://example.org/rel/other"] = "https://library.example.org/opds2/catalog?page=3" }, items.hrefs)
		is_nil(facets); eq("https://library.example.org/search?query=%s", search_url); local dune = items[2]
		same({ "Dune FR", "Frank H", "Ace, Orbit", "1965-08-01", "en, fr", "Dune Chronicles", "2.5", "<p>Planete.</p>" },
			{ dune.title, dune.author, dune.publisher, dune.published, dune.language, dune.series, dune.series_index, dune.content })
		same({ { type = "borrow" }, { type = "application/epub+zip", href = "https://library.example.org/files/1.epub", title = "EPUB FR" },
			{ type = "application/epub+zip", href = "https://library.example.org/adept/1" }, { type = "application/vnd.comicbook+zip", href = "https://library.example.org/files/1.cbz", title = "Comic" },
			{ type = "text/html", href = "https://library.example.org/web" } }, dune.acquisitions)
		same({ "https://library.example.org/img/small.jpg", "https://library.example.org/img/small.jpg", true }, { dune.thumbnail, dune.cover_url, dune.lazy_load_cover })
		same({ "Unknown", "Cee Contributor", "Saga", "3" }, { items[4].title, items[4].author, items[4].series, items[4].series_index }); is_nil(items[4].cover_url)
		local en = Mapper.map(catalog, BASE, context({ language = "en", prefer_large_covers = true })); same({ "Dune", "https://library.example.org/img/large.jpg" }, { en[2].title, en[2].cover_url })
		eq("Frank H", Mapper.map(catalog, BASE, context({ language = "fr" }))[2].author)
		local sized = Mapper.map({ links = { { rel = "self", href = BASE } }, publications = {
			{ metadata = { title = "Sized" }, links = { { rel = ACQ, href = "/x.epub", type = "application/epub+zip" } }, images = { { href = "big.jpg", width = 600, height = 800 }, { href = "small.jpg", width = 100, height = 100 } } },
			{ metadata = { title = "Unsized" }, links = { { rel = ACQ, href = "/y.epub", type = "application/epub+zip" } }, images = { { href = "/only.jpg" } } },
			{ metadata = { title = "Templated" }, images = { { href = "/x{?id}", templated = true } } } } }, BASE, context())
		same({ "https://library.example.org/opds2/small.jpg", "https://library.example.org/opds2/big.jpg", "https://library.example.org/only.jpg", nil, true },
			{ sized[1].thumbnail, sized[1].image, sized[2].thumbnail, sized[3].cover_url, sized[1].lazy_load_cover })
		local faceted = { metadata = { title = "G" }, links = { { rel = "self", href = "/opds2/catalog?page=2" }, { rel = "search", href = "/search{?query}", type = "application/opds+json", templated = true } },
			navigation = { { rel = "http://opds-spec.org/facet", href = "/fn", title = "Newest" }, { href = "/n", title = "N" } }, facets = { { metadata = { title = "Genre" }, links = {
				{ title = "Science fiction", href = "/opds2/catalog?page=2", rel = "self", properties = { numberOfItems = 12 } }, { title = "Fantasy", href = "?genre=fantasy", properties = { numberOfItems = 8 } } } } },
			publications = { { metadata = { title = "Main" } } } }
		local facet_items, facet_map, facet_search = Mapper.map(faceted, BASE, context()); same({ "N", "Main" }, titles(facet_items)); eq("https://library.example.org/search?query=%s", facet_search)
		same({ Filters = { { title = "Newest", href = "https://library.example.org/fn" } }, Genre = { { title = "Science fiction", href = BASE, ["thr:count"] = "12", ["opds:activeFacet"] = "true" },
			{ title = "Fantasy", href = "https://library.example.org/opds2/catalog?genre=fantasy", ["thr:count"] = "8" } } }, facet_map)
		local grouped = { links = { { rel = "self", href = "/opds2/catalog?page=2" }, { rel = "search", href = "/search{?query}", type = "application/opds+json", templated = true } },
			navigation = { { rel = "http://opds-spec.org/facet", href = "/facet", title = "Facet" }, { href = "/top", title = "Top" } }, groups = {
				{ metadata = { title = "Linked" }, links = { { rel = "self", href = "/linked" } }, publications = { { metadata = { title = "Ignored" } } } },
				{ metadata = { title = "NavGroup" }, navigation = { { href = "/g/n1", title = "First" }, { rel = "http://opds-spec.org/facet", href = "/gf", title = "GroupFacet" } } },
				{ metadata = { title = "Shelf" }, publications = { { metadata = { title = "In Shelf" }, links = { { rel = ACQ, href = "/s.epub", type = "application/epub+zip" } } }, { metadata = { title = "In Shelf 2" } } } },
				{ metadata = { title = "Broken" }, links = { { href = "" } } }, { metadata = { title = "Templated" }, links = { { href = "/t{?q}", templated = true } } } }, publications = { { metadata = { title = "Main" } } } }
		local debug = {}; local group_items, group_facets = Mapper.map(grouped, BASE, context(), function(...) debug[#debug + 1] = table.concat({ ... }, " ") end)
		same({ "Top", "Linked", "NavGroup - First", "Shelf", "Main" }, titles(group_items)); same({ BASE .. "#opdsplus-group=3", "2" }, { group_items[4].url, group_items[4].mandatory })
		same({ "https://library.example.org/linked", "https://library.example.org/g/n1", "https://library.example.org/top" }, { group_items[2].url, group_items[3].url, group_items[1].url })
		local dtext = table.concat(debug, "\n"); match("Skipping OPDS 2.0 group without a link: Broken", dtext); match("Skipping OPDS 2.0 group without a link: Templated", dtext)
		same({ NavGroup = { { title = "GroupFacet", href = "https://library.example.org/gf" } }, Filters = { { title = "Facet", href = "https://library.example.org/facet" } } }, group_facets)
		same({ 3, nil, nil }, { Mapper.shelfIndex(BASE .. "#opdsplus-group=3"), Mapper.shelfIndex(BASE .. "#opdsplus-group=x"), Mapper.shelfIndex(nil) })
		local shelf_items, shelf_facets = Mapper.map(grouped, BASE .. "#opdsplus-group=3", context()); same({ "In Shelf", "In Shelf 2" }, titles(shelf_items)); same({ {}, nil }, { shelf_items.hrefs, shelf_facets })
		same({ 0, 0 }, { #Mapper.map(grouped, BASE .. "#opdsplus-group=1", context()), #Mapper.map(grouped, BASE .. "#opdsplus-group=9", context()) })
		local sync_items, sync_facets, sync_search = Mapper.map(grouped, BASE, context({ sync = true }))
		assert.is_truthy(table.concat(titles(sync_items), "|"):find("In Shelf", 1, true)); is_nil(sync_facets or sync_search)
		local groups = { { metadata = { title = "A" }, publications = { { metadata = { title = "Book A" } } } }, { metadata = { title = "B" }, publications = { { metadata = { title = "Book B" } } } } }
		local in_place, only_facets, only_search = Mapper.map({ links = grouped.links, groups = groups }, BASE, context()); same({ "Book A", "Book B" }, titles(in_place)); is_nil(only_facets); eq("https://library.example.org/search?query=%s", only_search)
	end)
end)
