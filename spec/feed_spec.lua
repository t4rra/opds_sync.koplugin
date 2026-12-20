local helper = require("helper")
local dkjson = require("dkjson")
local eq, same, is_nil, is_true, is_false, match = assert.equals, assert.same, assert.is_nil, assert.is_true, assert.is_false, assert.matches

describe("feed", function()
	after_each(helper.reset)
	local function fresh(name, stubs) helper.reset(); return helper.load(name, stubs or {}) end
	local function registry()
		local m = { ["application/epub+zip"] = "epub", ["application/pdf"] = "pdf", ["application/x-cbz"] = "cbz", ["application/vnd.comicbook+zip"] = "cbz" }
		return { mimeToExt = function(_, mime) return m[mime] end, hasProvider = function(_, file, mime)
			if mime then return m[mime] ~= nil end; local ext = type(file) == "string" and file:match("%.([^./]+)$"); return ext == "epub" or ext == "pdf" or ext == "cbz"
		end }
	end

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

	it("entry parses titles, authors, details, dates/bounds and series precedence", function()
		local Entry = fresh("feed.entry")
		local function series(e) return { Entry.parseEntrySeries(e) } end
		local function index(raw) return select(2, Entry.parseEntrySeries({ ["dc:series"] = "Dune", ["dc:series_index"] = raw })) end
		same({ "Dune", "Div Title", "Unknown", "Untitled" }, { Entry.parseEntryTitle("Dune"), Entry.parseEntryTitle({ type = "xhtml", div = "Div Title" }),
			Entry.parseEntryTitle({}), Entry.parseEntryTitle({ type = "xhtml", div = "" }, "Untitled") })
		same({ "Ann, Bob, Cy", "Ann, Cy", "Ann, Bob", nil, nil }, { Entry.parseEntryAuthor({ { name = "Ann" }, { name = "Bob" }, { name = "Cy" } }),
			Entry.parseEntryAuthor({ { name = "Ann" }, { uri = "x" }, "junk", { name = {} }, { name = "Cy" } }),
			Entry.parseEntryAuthor({ name = { "Ann", "Bob" } }), Entry.parseEntryAuthor(nil, "Unknown Author"), Entry.parseEntryAuthor("Ann") })
		local p, d, l = Entry.parseEntryDetails({ ["dcterms:publisher"] = " Allen & Unwin ", ["dcterms:issued"] = "1937-09-21T00:00:00+00:00", ["dcterms:language"] = "eng" })
		same({ "Allen & Unwin", "1937-09-21", "eng", "1937-09-21", nil },
			{ p, d, l, Entry.formatDate(" 1937-09-21T00:00:00Z "), Entry.formatDate("   ") })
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

	it("catalog validates URLs, builds root entries/items, edits checkpoints and deletes", function()
		local Catalog = fresh("catalog")
		local function numbered(menu) for i, e in ipairs(menu) do e.idx = i end; return menu end
		local function input(o)
			local value = { title = "Shelf", url = "https://example.org/opds", username = "", password = "" }
			for key, item in pairs(o or {}) do value[key] = item end
			return value
		end
		for _, c in ipairs({ { "https://a.opds/x", "https://a.opds/x" }, { "localhost:8080/opds", "http://localhost:8080/opds" }, { "http://calibre_web:8083/opds", "http://calibre_web:8083/opds" },
			{ "[::1]:8083/opds", "http://[::1]:8083/opds" }, { "HTTP://Example.org/OPDS", "http://Example.org/OPDS" }, { "  https://a.opds/x \n", "https://a.opds/x" } }) do same({ true, c[2] }, { Catalog.validateUrl(c[1]) }, c[1]) end
		for _, c in ipairs({ { "", "URL cannot be empty" }, { "ftp://a.opds/x", "Only HTTP and HTTPS protocols are supported" }, { "http://", "Missing hostname" },
			{ "http://exa mple.org/x", "Invalid hostname format" }, { "http://fe80::1/x", "Invalid hostname format" }, { "http://a.opds:65536/x", "Invalid port" } }) do same({ false, c[2] }, { Catalog.validateUrl(c[1]) }, c[1]) end
		local Localized = fresh("catalog", { gettext = function(text) return "<" .. text .. ">" end }); eq("<URL cannot be empty>", select(2, Localized.validateUrl(""))); Catalog = fresh("catalog")
		local session = Catalog.session({ text = "Root", url = "https://user:pass@Example.org:443/opds", username = "u", password = "p", collection = true })
		same({ "Root", "u", "p", true, "https://example.org:443" },
			{ session.title, session.username, session.password, session.collection, session.origin })
		same({ username = "u", password = "p", basic_auth_origin = "https://example.org:443", sync = true }, Catalog.context(session, true))
		local headers = { { name = "X-Api-Key", value = "k" } }
		local entry = Catalog.buildRootEntry({ title = "Lib", url = "https://e.org/opds", username = "ann", password = "pw", headers = headers, sync = true, mirror = true })
		same({ "\u{f46a} \u{f2c0}", "Lib", "ann", "pw" }, { entry.mandatory, entry.text, entry.username, entry.password }); same(headers, entry.headers)
		is_true(entry.sync and entry.mirror)
		same({ "", "\u{f46a} " }, { Catalog.buildRootEntry({ title = "Bare", url = "http://x/opds" }).mandatory,
			Catalog.buildRootEntry({ title = "M", url = "u", mirror = true }).mandatory })
		local menu = Catalog.rootItems({ { title = "A", url = "http://a.opds" }, { title = "B", url = "http://b.opds" } })
		same({ "A", "B", 2 }, { menu[1].text, menu[2].text, #menu })
		local servers = {}; menu = numbered(Catalog.rootItems(servers))
		local itemnumber, refresh = Catalog.edit(servers, menu, input({ title = "New", url = "example.org/opds", username = "me", password = "secret", sync = true, headers = headers, mirror = true }))
		same({ 1, true }, { itemnumber, refresh }); same({ "http://example.org/opds", "me", "secret" }, { servers[1].url, servers[1].username, servers[1].password })
		is_true(servers[1].sync and servers[1].mirror); headers[1].value = "changed"; same({ "k", menu[1] }, { servers[1].headers[1].value, Catalog.buildRootEntry(servers[1]) })
		local a, b = { title = "A", url = "http://a.opds" }, { title = "B", url = "http://b.opds", username = "old", password = "oldpw", sync = true,
			last_download = "http://b.opds/book/9", headers = { { name = "X-Old", value = "1" } } }
		servers = { a, b, { title = "C", url = "http://c.opds" } }; menu = numbered(Catalog.rootItems(servers))
		itemnumber, refresh = Catalog.edit(servers, menu, input({ title = "B renamed", url = "b.opds", headers = {} }), menu[2])
		same({ -1, true }, { itemnumber, refresh }); same({ "B renamed", "http://b.opds" }, { servers[2].title, servers[2].url })
		is_nil(servers[2].username or servers[2].password or servers[2].sync or servers[2].headers); same({ "http://b.opds/book/9", "B renamed", "" }, { servers[2].last_download, menu[2].text, menu[2].mandatory })
		Catalog.edit(servers, menu, input({ title = "B moved", url = "https://moved.opds" }), menu[2]); is_nil(servers[2].last_download); is_nil(servers[2].sync)
		is_false(select(2, Catalog.edit(servers, menu, input(), menu[1], true)))
		servers = { { title = "A", url = "http://a.example/opds" }, { title = "B", url = "http://b.example/opds" }, { title = "C", url = "http://c.example/opds" } }
		menu = numbered(Catalog.rootItems(servers)); same(menu, Catalog.delete(servers, menu, menu[3])); same({ "A", "B", "A", "B" }, { servers[1].title, servers[2].title, menu[1].text, menu[2].text }); is_nil(menu[3])
		servers = {}; menu = numbered(Catalog.rootItems(servers))
		Catalog.edit(servers, menu, input({ collection = true }))
		is_true(servers[1].collection); is_true(menu[1].collection)
		menu[1].idx = 1
		is_true(Catalog.buildRootEntry({ title = "T", url = "http://t.opds", collection = true }).collection)
		is_nil(Catalog.buildRootEntry({ title = "Bare", url = "http://b.opds" }).collection)
		Catalog.edit(servers, menu, input({ collection = false }), menu[1])
		is_nil(servers[1].collection); is_nil(menu[1].collection)
		Catalog.edit(servers, menu, input(), menu[1])
		is_nil(servers[1].collection)
	end)

	it("catalog adding a subcatalog without refresh leaves the current item table untouched", function()
		local Catalog = fresh("catalog")
		local servers = { { title = "Shelf", url = "http://shelf.example/opds" } }
		local item_table = { { text = "Book", url = "http://shelf.example/opds/book/1" } }
		local itemnumber, refresh = Catalog.edit(servers, item_table, { title = "Sub", url = "sub.example/opds" }, nil, true)
		same({ 2, false }, { itemnumber, refresh })
		same({ "Sub", "http://sub.example/opds" }, { servers[2].title, servers[2].url })
		same({ { text = "Book", url = "http://shelf.example/opds/book/1" } }, item_table)
		is_nil(item_table[2])
	end)

	it("atom maps OPDS1 navigation, acquisitions, cover selection and pdf links", function()
		local BASE = "https://library.example.org/opds/catalog"
		local Atom = fresh("feed.atom", { luxl = {}, ["document/documentregistry"] = registry() })
		local catalog = { feed = {
			link = {
				{ type = "application/atom+xml;profile=opds-catalog", rel = "self", href = "/opds/catalog" },
				{ type = "application/atom+xml;profile=opds-catalog", rel = "next", href = "?page=2" },
				{ type = "text/html", rel = "alternate", href = "/html" },
			},
			entry = {
				{ id = "dune", title = "Dune", author = { name = "Frank Herbert" },
					["dc:series"] = "Dune Chronicles", ["dc:series_index"] = "1",
					["dcterms:publisher"] = "Ace", ["dcterms:issued"] = "1965-08-01T00:00:00Z", ["dcterms:language"] = "eng",
					content = "Arrakis.", link = {
						{ rel = "http://opds-spec.org/acquisition", href = "/dune.epub", type = "application/epub+zip", title = "EPUB" },
						{ rel = "http://opds-spec.org/acquisition/borrow", href = "/borrow/1" },
						{ rel = "http://opds-spec.org/image", href = "/cover.jpg" },
						{ rel = "http://opds-spec.org/image/thumbnail", href = "/thumb.jpg" },
						{ rel = "subsection", type = "application/atom+xml;profile=opds-catalog", href = "/dune" },
					} },
				{ id = "pdf", title = { type = "xhtml", div = "PDF Book" }, author = { name = "Ann" },
					link = { { title = "pdf", type = "text/html", href = "/files/42" } } },
			},
		} }
		local items = Atom.map(catalog, BASE)
		same({ self = BASE, next = BASE .. "?page=2" }, items.hrefs)
		local dune, pdf = items[1], items[2]
		same({ "Dune - Frank Herbert", "Dune", "Frank Herbert", "Ace", "1965-08-01", "eng", "Dune Chronicles", "1", "Arrakis." },
			{ dune.text, dune.title, dune.author, dune.publisher, dune.published, dune.language, dune.series, dune.series_index, dune.content })
		same({ { type = "application/epub+zip", href = "https://library.example.org/dune.epub", title = "EPUB" }, { type = "borrow" } }, dune.acquisitions)
		same({ "https://library.example.org/thumb.jpg", "https://library.example.org/thumb.jpg", true },
			{ dune.thumbnail, dune.cover_url, dune.lazy_load_cover })
		eq("https://library.example.org/dune", dune.url)
		same({ "PDF Book - Ann", { { type = "pdf", href = "https://library.example.org/files/42.pdf" } } }, { pdf.text, pdf.acquisitions })
		is_nil(pdf.cover_url)
	end)

	it("opds2 maps localized publications, acquisitions, images, groups and shelves", function()
		local BASE, ACQ = "https://library.example.org/opds2/catalog?page=2", "http://opds-spec.org/acquisition"; local Mapper
		local function context(o)
			local c = { sync = false }
			for k, v in pairs(o or {}) do c[k] = v end; return c
		end
		local function titles(items) local out = {} for i, item in ipairs(items) do out[i] = item.text end; return out end
		helper.reset(); helper.stub("document/documentregistry", registry()); Mapper = helper.load("feed.opds2")
		local catalog = { metadata = { title = "Catalog" }, links = { { rel = "self", href = "/opds2/catalog?page=2", type = "application/opds+json" },
				{ rel = { "next", "http://example.org/rel/other" }, href = "?page=3" } },
			navigation = { { href = "/new", title = { en = "New", fr = "Nouveau" } }, { rel = "self", href = "/self", title = "Self" }, { href = "", title = "Broken" } },
			publications = {
				{ metadata = { title = { en = "Dune", fr = "Dune FR" }, author = { { name = { en = "Frank Herbert", fr = "Frank H" } } }, publisher = { { name = { en = "Ace" } }, "Orbit" },
					language = { "en", "fr", 3 }, published = "1965-08-01T00:00:00Z", description = { en = "<p>Desert.</p>", fr = "<p>Planete.</p>" }, belongsTo = { series = { name = "Dune Chronicles", position = 2.5 } } },
					links = { { rel = ACQ .. "/borrow", href = "/borrow/1" }, { rel = ACQ, href = "/files/1.epub", type = "application/epub+zip", title = { en = "EPUB", fr = "EPUB FR" } },
						{ rel = ACQ, href = "/adept/1", type = "application/vnd.adobe.acsm+zip", properties = { indirectAcquisition = { { type = "application/epub+zip" } } } },
						{ rel = "alternate", href = "/alt", type = "application/epub+zip" }, { rel = ACQ, href = "/files/1.cbz", type = "application/vnd.comicbook+zip", title = "Comic" }, { rel = ACQ, href = "/web", type = "text/html" } },
					images = { { href = "/img/small.jpg", rel = "http://opds-spec.org/thumbnail", width = 100, height = 100 }, { href = "/img/large.jpg", rel = "http://opds-spec.org/image", width = 600, height = 900 }, { href = "/img/mid.jpg", width = 300, height = 400 } } },
				{ metadata = { title = { fr = "Seulement" } }, links = {} }, { metadata = { author = "Cee Contributor", belongsTo = { collection = { name = { en = "Saga" }, position = 3 } } } } } }
		local items = Mapper.map(catalog, BASE, context({ language = "fr_FR" }))
		same({ "Nouveau", "Dune FR - Frank H", "Seulement", "Unknown - Cee Contributor" }, titles(items))
		same({ self = "https://library.example.org/opds2/catalog?page=2", next = "https://library.example.org/opds2/catalog?page=3", ["http://example.org/rel/other"] = "https://library.example.org/opds2/catalog?page=3" }, items.hrefs)
		local dune = items[2]
		same({ "Dune FR", "Frank H", "Ace, Orbit", "1965-08-01", "en, fr", "Dune Chronicles", "2.5", "<p>Planete.</p>" },
			{ dune.title, dune.author, dune.publisher, dune.published, dune.language, dune.series, dune.series_index, dune.content })
		same({ { type = "borrow" }, { type = "application/epub+zip", href = "https://library.example.org/files/1.epub", title = "EPUB FR" },
			{ type = "application/epub+zip", href = "https://library.example.org/adept/1" }, { type = "application/vnd.comicbook+zip", href = "https://library.example.org/files/1.cbz", title = "Comic" },
			{ type = "text/html", href = "https://library.example.org/web" } }, dune.acquisitions)
		same({ "https://library.example.org/img/small.jpg", "https://library.example.org/img/small.jpg", true }, { dune.thumbnail, dune.cover_url, dune.lazy_load_cover })
		same({ "Unknown", "Cee Contributor", "Saga", "3" }, { items[4].title, items[4].author, items[4].series, items[4].series_index }); is_nil(items[4].cover_url)
		eq("Frank H", Mapper.map(catalog, BASE, context({ language = "fr" }))[2].author)
		local sized = Mapper.map({ links = { { rel = "self", href = BASE } }, publications = {
			{ metadata = { title = "Sized" }, links = { { rel = ACQ, href = "/x.epub", type = "application/epub+zip" } }, images = { { href = "big.jpg", width = 600, height = 800 }, { href = "small.jpg", width = 100, height = 100 } } },
			{ metadata = { title = "Unsized" }, links = { { rel = ACQ, href = "/y.epub", type = "application/epub+zip" } }, images = { { href = "/only.jpg" } } },
			{ metadata = { title = "Templated" }, images = { { href = "/x{?id}", templated = true } } } } }, BASE, context())
		same({ "https://library.example.org/opds2/small.jpg", "https://library.example.org/opds2/big.jpg", "https://library.example.org/only.jpg", nil, true },
			{ sized[1].thumbnail, sized[1].image, sized[2].thumbnail, sized[3].cover_url, sized[1].lazy_load_cover })
		local with_nav = { metadata = { title = "G" }, links = { { rel = "self", href = "/opds2/catalog?page=2" } },
			navigation = { { href = "/n", title = "N" } }, publications = { { metadata = { title = "Main" } } } }
		local nav_items = Mapper.map(with_nav, BASE, context()); same({ "N", "Main" }, titles(nav_items)); eq("https://library.example.org/n", nav_items[1].url)
		local grouped = { links = { { rel = "self", href = "/opds2/catalog?page=2" } },
			navigation = { { href = "/top", title = "Top" } }, groups = {
				{ metadata = { title = "Linked" }, links = { { rel = "self", href = "/linked" } }, publications = { { metadata = { title = "Ignored" } } } },
				{ metadata = { title = "NavGroup" }, navigation = { { href = "/g/n1", title = "First" } } },
				{ metadata = { title = "Shelf" }, publications = { { metadata = { title = "In Shelf" }, links = { { rel = ACQ, href = "/s.epub", type = "application/epub+zip" } } }, { metadata = { title = "In Shelf 2" } } } },
				{ metadata = { title = "Broken" }, links = { { href = "" } } }, { metadata = { title = "Templated" }, links = { { href = "/t{?q}", templated = true } } } }, publications = { { metadata = { title = "Main" } } } }
		local group_items = Mapper.map(grouped, BASE, context())
		same({ "Top", "Linked", "NavGroup - First", "Shelf", "Main" }, titles(group_items)); same({ BASE .. "#opdssync-group=3", "2" }, { group_items[4].url, group_items[4].mandatory })
		same({ "https://library.example.org/linked", "https://library.example.org/g/n1", "https://library.example.org/top" }, { group_items[2].url, group_items[3].url, group_items[1].url })
		same({ 3, nil, nil }, { Mapper.shelfIndex(BASE .. "#opdssync-group=3"), Mapper.shelfIndex(BASE .. "#opdssync-group=x"), Mapper.shelfIndex(nil) })
		local shelf_items = Mapper.map(grouped, BASE .. "#opdssync-group=3", context()); same({ "In Shelf", "In Shelf 2" }, titles(shelf_items)); same({}, shelf_items.hrefs)
		same({ 0, 0 }, { #Mapper.map(grouped, BASE .. "#opdssync-group=1", context()), #Mapper.map(grouped, BASE .. "#opdssync-group=9", context()) })
		local sync_items = Mapper.map(grouped, BASE, context({ sync = true }))
		assert.is_truthy(table.concat(titles(sync_items), "|"):find("In Shelf", 1, true))
		local groups = { { metadata = { title = "A" }, publications = { { metadata = { title = "Book A" } } } }, { metadata = { title = "B" }, publications = { { metadata = { title = "Book B" } } } } }
		local in_place = Mapper.map({ links = grouped.links, groups = groups }, BASE, context()); same({ "Book A", "Book B" }, titles(in_place))
	end)
end)
