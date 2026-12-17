local helper = require("helper")
local lfs = require("lfs")
local eq, same, is_nil, is_true, is_false, is_table = assert.equals, assert.same, assert.is_nil, assert.is_true, assert.is_false, assert.is_table

local CATALOG = "https://library.example.org/opds"
local function fresh(name, stubs) helper.reset(); return helper.load(name, stubs or {}) end
local function tracked(ids, files)
	local manifest = { version = 1, catalogs = { [CATALOG] = {} } }
	for i, id in ipairs(ids) do manifest.catalogs[CATALOG][id] = { file = files[i] } end
	return manifest
end

describe("mirror", function()
	after_each(helper.reset)

	it("normalizes dirs, round-trips wrapper/legacy manifests, backs up atomically and recovers corrupt files", function()
		local Mirror, dir = fresh("mirror"), helper.tmpdir()
		eq("/sync", Mirror.normalizeDir("/sync///")); eq("/", Mirror.normalizeDir("////")); eq("/", Mirror.normalizeDir(nil))
		eq("/sync/" .. Mirror.MANIFEST_NAME, Mirror.manifestPath("/sync/")); eq("/" .. Mirror.MANIFEST_NAME, Mirror.manifestPath("/")); same({ version = 1, catalogs = {} }, Mirror.load(dir))
		local manifest = Mirror.load(dir); Mirror.trackDownloads(manifest, dir, CATALOG, { { mirror_identity = "a", file = dir .. "/a.epub" } })
		is_true(Mirror.save(dir, manifest)); eq("a.epub", Mirror.load(dir).catalogs[CATALOG].a.file)
		helper.write(Mirror.manifestPath(dir), 'return { data = { version = 1, catalogs = { ["' .. CATALOG .. '"] = { legacy = { file = "legacy.epub" } } } } }')
		eq("legacy.epub", Mirror.load(dir).catalogs[CATALOG].legacy.file); is_true(Mirror.save(dir, manifest)); is_true(helper.exists(Mirror.manifestPath(dir) .. ".old"))
		helper.write(Mirror.manifestPath(dir), "not lua{{{"); eq("legacy.epub", Mirror.load(dir).catalogs[CATALOG].legacy.file)
		os.remove(Mirror.manifestPath(dir)); os.remove(Mirror.manifestPath(dir) .. ".old"); helper.write(Mirror.manifestPath(dir), "not lua{{{")
		same({ version = 1, catalogs = {} }, Mirror.load(dir)); os.remove(Mirror.manifestPath(dir)); assert(lfs.mkdir(Mirror.manifestPath(dir)))
		is_false(Mirror.save(dir, { version = 1, catalogs = {} }))
	end)

	it("derives identity before href, reconciles only tracked files safely, supports root dir and tracks valid items", function()
		local Mirror, dir = fresh("mirror"), helper.tmpdir(); local outside, outside2 = helper.tmpdir(), helper.tmpdir()
		eq("id", Mirror.identity({ id = "id" }, { href = "u" })); eq("u", Mirror.identity({ id = "" }, { href = "u" })); eq("u", Mirror.identity({}, { href = "u" })); is_nil(Mirror.identity({ id = 7 }, {}))
		helper.write(dir .. "/gone.epub", "gone"); helper.write(dir .. "/kept.epub", "kept"); helper.write(dir .. "/mine.epub", "untracked")
		local manifest = tracked({ "gone", "kept" }, { "gone.epub", "kept.epub" }); local result = Mirror.reconcile(dir, manifest, CATALOG, { kept = true })
		same({ dir .. "/gone.epub" }, result.deleted); is_false(helper.exists(dir .. "/gone.epub")); is_true(helper.exists(dir .. "/kept.epub")); is_true(helper.exists(dir .. "/mine.epub")); is_nil(manifest.catalogs[CATALOG].gone); is_table(manifest.catalogs[CATALOG].kept)
		helper.write(dir .. "/still.epub", "x"); manifest = tracked({ "still" }, { "still.epub" }); result = Mirror.reconcile(dir, manifest, CATALOG, {})
		eq("empty", result.skipped); is_true(helper.exists(dir .. "/still.epub")); is_table(manifest.catalogs[CATALOG].still)
		manifest = tracked({ "ghost", "folder" }, { "ghost.epub", "folder.epub" }); assert(lfs.mkdir(dir .. "/folder.epub")); result = Mirror.reconcile(dir, manifest, CATALOG, { other = true })
		eq(2, result.missing); same({}, result.deleted); eq("directory", lfs.attributes(dir .. "/folder.epub", "mode")); is_nil(manifest.catalogs[CATALOG].ghost); is_nil(manifest.catalogs[CATALOG].folder)
		helper.write(dir .. "/target.epub", "target"); assert(lfs.link(dir .. "/target.epub", dir .. "/link.epub", true)); manifest = tracked({ "link" }, { "link.epub" })
		result = Mirror.reconcile(dir, manifest, CATALOG, { other = true }); same({ dir .. "/link.epub" }, result.deleted); is_true(helper.exists(dir .. "/target.epub"))
		helper.write(dir .. "/locked.epub", "locked"); manifest = tracked({ "locked" }, { "locked.epub" }); local original_remove = os.remove
		helper.global("os", { remove = function(path) if path == dir .. "/locked.epub" then return nil, "denied" end; return original_remove(path) end })
		local ok; ok, result = pcall(Mirror.reconcile, dir, manifest, CATALOG, { other = true }); is_true(ok); same({ { file = dir .. "/locked.epub" } }, result.failed)
		same({}, result.deleted); is_table(manifest.catalogs[CATALOG].locked); is_true(helper.exists(dir .. "/locked.epub"))
		helper.write(outside .. "/outside.epub", "outside"); helper.write(dir .. "/kept.epub", "kept")
		manifest = tracked({ "rel", "abs", "dot", "sib" }, { "../" .. outside:match("[^/]+$") .. "/outside.epub", outside .. "/outside.epub", "sub/./../kept.epub", dir .. "-sibling/outside.epub" })
		result = Mirror.reconcile(dir, manifest, CATALOG, { other = true }); eq(4, result.refused); same({}, result.deleted); eq("outside", helper.read(outside .. "/outside.epub")); eq("kept", helper.read(dir .. "/kept.epub"))
		for _, id in ipairs({ "rel", "abs", "dot", "sib" }) do is_table(manifest.catalogs[CATALOG][id]) end
		local root_manifest = { version = 1, catalogs = { [CATALOG] = { gone = { file = outside .. "/outside.epub" }, ghost = { file = outside .. "/ghost.epub" } } } }
		result = Mirror.reconcile("/", root_manifest, CATALOG, { other = true }); same({ outside .. "/outside.epub" }, result.deleted); eq(1, result.missing); is_false(helper.exists(outside .. "/outside.epub"))
		is_nil(root_manifest.catalogs[CATALOG].gone); is_nil(root_manifest.catalogs[CATALOG].ghost)
		local tracked_manifest = { version = 1, catalogs = {} }
		Mirror.trackDownloads(tracked_manifest, dir, CATALOG, { { mirror_identity = "in", file = dir .. "/sub/in.epub" }, { mirror_identity = "out", file = outside2 .. "/out.epub" },
			{ mirror_identity = "sib", file = dir .. "-x/sib.epub" }, { file = dir .. "/no-id.epub" }, { mirror_identity = "no-file" }, { mirror_identity = 7, file = dir .. "/bad.epub" }, "not a table" })
		local catalog = tracked_manifest.catalogs[CATALOG]; eq("sub/in.epub", catalog["in"].file); eq(outside2 .. "/out.epub", catalog.out.file); eq(dir .. "-x/sib.epub", catalog.sib.file); is_nil(catalog["no-id"] or catalog["no-file"] or catalog[7])
	end)
end)

describe("downloads pure helpers", function()
	local Downloads, Sync
	before_each(function()
		helper.reset()
		local registry = { hasProvider = function(_, file, mimetype)
			if mimetype then local base = tostring(mimetype):match("^%s*([^;%s]+)"):lower(); return base == "application/epub+zip" or base == "application/pdf" end
			local ext = type(file) == "string" and file:match("%.([^./]+)$"); return ext == "epub" or ext == "pdf" or ext == "cbr"
		end, mimeToExt = function(_, mime) return ({ ["application/epub+zip"] = "epub", ["application/pdf"] = "pdf" })[tostring(mime):lower()] end }
		helper.global("DocumentRegistry", registry); helper.global("G_reader_settings", { readSetting = function(_, key) if key == "download_dir" then return "/books" end end })
		local stubs = { device = { home_dir = "/sdcard", isAndroid = function() return false end }, ["document/documentregistry"] = registry, docsettings = {}, ltn12 = {}, socket = {},
			socketutil = { set_timeout = function() end, reset_timeout = function() end }, ["socket.http"] = {}, ["net.http"] = { Errors = {} },
			["ui/uimanager"] = { show = function() end, close = function() end, scheduleIn = function() end, unschedule = function() end } }
		for _, name in ipairs({ "ui/widget/buttondialog", "ui/widget/confirmbox", "ui/widget/infomessage", "ui/widget/inputdialog", "ui/widget/spinwidget", "ui/bidi", "ui/downloadmgr", "ui/progress_dialog", "ui/trapper" }) do stubs[name] = {} end
		Sync = helper.load("sync", stubs); Downloads = helper.load("downloads", stubs)
	end)
	after_each(helper.reset)

	it("parses sync filetypes, builds local paths and derives filetypes from href/MIME", function()
		same({ epub = true, pdf = true }, Sync.parseFiletypes(" EPUB, , pdf ,epub,")); is_nil(Sync.parseFiletypes(nil)); is_nil(Sync.parseFiletypes("  , , "))
		local sync_browser = { sync = true, settings = { sync_dir = "/sync" }, getServerFileName = function() return "should-not-be-used.epub" end }
		eq("/sync/Dune.epub", Downloads.localPath(sync_browser, "Dune", "EPUB", "https://x/book")); eq("/sync/AC_DC.epub", Downloads.localPath(sync_browser, "AC/DC", "epub", "https://x/book"))
		local asked; local browser = { sync = false, settings = {}, getServerFileName = function(_, url, filetype) asked = { url, filetype }; return "Server Name.epub" end }
		eq("/books/Dune.epub", Downloads.localPath(browser, "Dune", "EPUB", "https://x/book")); eq("/books/Server Name.epub", Downloads.localPath(browser, nil, "epub", "https://x/book")); same({ "https://x/book", "epub" }, asked)
		helper.global("G_reader_settings", { readSetting = function(_, key) if key == "download_dir" then return "/" end end }); eq("/Dune.epub", Downloads.localPath(browser, "Dune", "epub", "https://x/book"))
		eq("epub", Downloads.getFiletype({ href = "https://x/dune.epub", type = "application/pdf" })); eq("pdf", Downloads.getFiletype({ href = "https://x/download/42", type = "application/pdf" }))
		eq("cbr", Downloads.getFiletype({ href = "https://x/download/42", type = "application/x-cbr" })); is_nil(Downloads.getFiletype({ href = "https://x/download/42", type = "application/zip" }))
	end)
end)

describe("stream progress", function()
	local Progress, provider, settings, saves
	local function remote(page, modified) return { position = page, page = page, completed = page == 10, modified = modified or "before" } end
	local function new(key, scope) return Progress.new(settings, key or "book", 10, function() saves = saves + 1 end, scope) end
	before_each(function()
		helper.reset(); Progress = helper.load("stream_progress")
		provider = { count = 10, target = function(_, page) return page, page == 10 end, same = function(a, b)
			return type(a) == "table" and type(b) == "table" and a.position == b.position and a.completed == b.completed and a.modified == b.modified
		end }
		settings, saves = {}, 0
	end)
	after_each(helper.reset)

	it("starts fresh from malformed records, drops bad/out-of-scope baselines and bounds painted pages", function()
		settings.stream_progress = { book = { page = 0, sync = { remote = { position = 1, page = 1, completed = false } } } }
		local p = new(); is_nil(p:page()); eq("remote", p:resolve(remote(3), provider))
		settings.stream_progress = { book = { page = 4, sync = { local_page = 4, scope = "a", remote = { position = -1, page = 4, completed = false } } } }
		p = new(); eq(4, p:page()); eq("conflict", p:resolve(remote(5), provider)); is_false(p:recordPage(11)); eq(4, p:page())
		settings.stream_progress = { book = { page = 3, sync = { remote = remote(3), scope = "a" } } }; p = new("book", "b"); eq(3, p:page()); eq("conflict", p:resolve(remote(4), provider))
		settings.stream_progress = {}; local q, flushes = new(), saves; for _, bad in ipairs({ 0, 11, 1.5, "x" }) do is_false(q:recordPage(bad)) end
		is_nil(q:page()); q:flush(); eq(flushes, saves); is_true(q:recordPage(4)); is_true(q:recordPage(7)); is_true(q:pending()); q:flush(); eq(flushes + 1, saves)
		eq(7, settings.stream_progress.book.page); q:flush(); eq(flushes + 1, saves)
	end)

	it("resolves equal/local/remote/conflict after acknowledgement and keeps local across baseline changes", function()
		local p = new(); eq("remote", p:resolve(remote(3), provider)); p:recordPage(3); p:acknowledge(remote(3), 3); eq("remote", p:resolve(remote(5, "new"), provider))
		p:recordPage(4); eq("local", p:resolve(remote(3), provider)); eq("conflict", p:resolve(remote(5, "new"), provider)); eq("equal", p:resolve(remote(4), provider))
		p:recordPage(7); p:recordPage(8); p:acknowledge(remote(7, "written"), 7); eq(8, p:page()); is_true(p:pending()); eq("local", p:resolve(remote(7, "written"), provider))
		p:flush(); eq(8, settings.stream_progress.book.page); eq(7, settings.stream_progress.book.sync.local_page); p:flush()
		settings.stream_progress = {}; p = new(); p:recordPage(2); eq("conflict", p:resolve(remote(9), provider)); p:keepLocal(remote(9)); eq("local", p:resolve(remote(9), provider)); is_true(p:pending()); eq(2, p:page())
		p = new("book", "account-a"); p:recordPage(3); p:acknowledge(remote(3), 3); p:recordPage(5); eq(5, p:page()); eq("local", new("book", "account-a"):resolve(remote(3), provider))
		local changed = new("book", "account-b"); eq(5, changed:page()); eq("conflict", changed:resolve(remote(3), provider))
	end)

	it("defers adopt/keepLocal until painted and cancelChoice never grants overwrite permission", function()
		local p = new(); p:recordPage(7); p:acknowledge(remote(7), 7); p:recordPage(2); p:adopt(remote(5, "other")); p:flush()
		eq(2, settings.stream_progress.book.page); is_true(p:pending()); p:recordPage(5); eq(5, p:page()); is_false(p:pending()); eq("other", settings.stream_progress.book.sync.remote.modified)
		settings.stream_progress = {}; p = new(); p:recordPage(3); p:acknowledge(remote(3), 3); p:keepLocal(remote(7, "other"), 5); p:flush()
		eq(3, settings.stream_progress.book.page); local reopened = new(); eq("remote", reopened:resolve(remote(7, "other"), provider)); p:recordPage(5); eq("local", p:resolve(remote(7, "other"), provider)); is_true(p:pending())
		settings.stream_progress = {}; p = new(); p:recordPage(3); p:acknowledge(remote(3), 3); p:adopt(remote(5, "chosen")); p:cancelChoice(); p:recordPage(5); is_true(p:pending()); eq(3, settings.stream_progress.book.sync.local_page)
		settings.stream_progress = {}; p = new(); p:recordPage(3); p:acknowledge(remote(3), 3); p:keepLocal(remote(7, "other"), 5); p:cancelChoice(); p:recordPage(5); is_true(p:pending()); eq(3, settings.stream_progress.book.sync.local_page)
	end)

	it("evicts only the oldest other saved stream", function()
		settings.stream_progress = {}; for i = 1, 500 do settings.stream_progress["old" .. i] = { page = 1, updated = i } end
		local p = new("new"); is_true(p:recordPage(1)); local count = 0; for _ in pairs(settings.stream_progress) do count = count + 1 end
		eq(Progress.MAX_SAVED_STREAMS, count); is_nil(settings.stream_progress.old1); is_table(settings.stream_progress.old500); is_table(settings.stream_progress.new)
	end)
end)

describe("stream provider", function()
	local Provider, http, state
	local BASE = "https://library.example/proxy"
	local KAVITA, KOMGA = BASE .. "/api/opds/secret/image?chapterId=42&pageNumber={pageNumber}", BASE .. "/opds/v1.2/books/book/pages/{pageNumber}"
	local KROOT, MROOT = BASE .. "/api/opds/secret", BASE .. "/opds/v1.2/"
	local AUTH, BOOK = BASE .. "/api/Plugin/authenticate?apiKey=secret&pluginName=KOReader-OPDS", BASE .. "/api/v1/books/book"
	local BOOKS = { kavita = { BASE .. "/api/Reader/chapter-info?chapterId=42&extractPdf=true", BASE .. "/api/Reader/get-progress?chapterId=42", BASE .. "/api/Reader/progress" }, komga = { BOOK, BOOK .. "/read-progress" } }
	local function routes(kind)
		http.routes = {}
		if kind == "kavita" then
			http:on(AUTH, function() return { code = 200, body = state.token_raw or ('{"token":"' .. state.token .. '"}') } end)
			http:on(BOOKS.kavita[1], function() return { code = 200, body = string.format('{"pages":%d,"volumeId":5,"seriesId":6,"libraryId":7}', state.count) } end)
			http:on(BOOKS.kavita[2], function() return { code = 200, body = string.format('{"chapterId":42,"pageNum":%s,"lastModifiedUtc":"%s"%s}',
				tostring(state.position), state.modified, state.locator and ',"bookScrollId":"' .. state.locator .. '"' or "") } end)
			http:on(BOOKS.kavita[3], function(_, body)
				state.write_attempts = (state.write_attempts or 0) + 1; if state.write_code then return { code = state.write_code } end
				state.writes, state.last_body = state.writes + 1, body; state.position = tonumber(body:match('"pageNum"%s*:%s*(%d+)')); state.completed = state.position == state.count; state.modified = "after"; return { code = 200, body = "true" }
			end)
		else
			http:on(BOOK, function()
				local progress = ""; if state.position ~= nil then progress = string.format(',"readProgress":{"page":%s,"completed":%s,"lastModified":"%s"}', tostring(state.position), tostring(state.completed), state.modified) end
				return { code = 200, body = string.format('{"id":"book","media":{"pagesCount":%d}%s}', state.count, progress) }
			end)
			http:on(BOOKS.komga[2], function(_, body)
				state.write_attempts = (state.write_attempts or 0) + 1; if state.write_code then return { code = state.write_code } end
				state.writes, state.last_body = state.writes + 1, body; state.position = tonumber(body:match('"page"%s*:%s*(%d+)')); state.completed = state.position == state.count; state.modified = "after"; return { code = 204 }
			end)
		end
	end
	local function make(kind)
		routes(kind)
		local provider, err = Provider.new(kind == "kavita" and KAVITA or KOMGA, 10, kind == "kavita" and KROOT or MROOT, "reader", "secret"); is_table(provider); is_nil(err); return provider
	end
	before_each(function()
		helper.reset(); http = helper.fake_http(); state = { position = 3, completed = false, modified = "before", count = 10, writes = 0, token = "token" }
		Provider = helper.load("stream_provider", { ["net.http"] = http, socketutil = { set_timeout = function() end, reset_timeout = function() end } })
	end)
	after_each(helper.reset)

	it("constructs only same-origin keyed links without userinfo/unsafe identities and defines targets", function()
		is_table(assert(Provider.new(KOMGA, 10, MROOT))); is_table(assert(Provider.new(KAVITA, 10, KROOT)))
		for _, case in ipairs({ { KAVITA, BASE .. "/api/opds/other" }, { KAVITA, "https://foreign.example/api/opds/secret" }, { KAVITA, "http://library.example/proxy/api/opds/secret" },
			{ KAVITA, "https://library.example:8443/proxy/api/opds/secret" }, { KAVITA, "https://library.example/other/api/opds/secret" }, { KAVITA:gsub("library%.example", "reader:secret@library.example"), KROOT },
			{ KOMGA, BASE .. "/another-app" }, { KOMGA:gsub("/book/", "/%%2e%%2e/"), MROOT }, { KOMGA, BASE:gsub("https://", "http://") .. "/opds/v1.2/" }, { KOMGA, "https://reader:secret@library.example/proxy/opds/v1.2/" } }) do
			local provider, err = Provider.new(case[1], 10, case[2]); is_nil(provider); assert.is_string(err)
		end
		for _, count in ipairs({ 0, -1, 10.5, math.huge }) do local provider, err = Provider.new(KOMGA, count, MROOT); is_nil(provider); assert.is_string(err) end
		local provider, err = Provider.new(KOMGA, 10, nil); is_nil(provider); assert.is_string(err); provider, err = Provider.new(KOMGA, 10, MROOT, 42); is_nil(provider); assert.is_string(err); eq(0, #http.requests)
		local kavita, komga = make("kavita"), make("komga"); eq(2, kavita:target(3)); is_false(select(2, kavita:target(3))); eq(10, kavita:target(10)); is_true(select(2, kavita:target(10))); eq(7, komga:target(7)); is_true(select(2, komga:target(10)))
		is_true(Provider.same({ position = 3, completed = false, modified = "a" }, { position = 3, completed = false, modified = "a" })); is_false(Provider.same({ position = 3, completed = false, modified = "a" }, { position = 3, completed = false, modified = "b" }))
		is_false(Provider.same({ position = 3, completed = false }, { position = 3, completed = true })); is_false(Provider.same(nil, {}))
	end)

	it("pulls/writes Kavita and Komga positions, conflicts, errors and invalid responses", function()
		local provider = make("kavita"); local baseline, err = provider:pull(); is_nil(err); eq(3, baseline.position); eq(4, baseline.page); is_false(baseline.completed)
		local result; result, err = provider:synchronize(baseline, 2); is_nil(err); is_table(result); is_true(result.written); is_nil(result.conflict); eq(2, result.remote.page)
		assert.is_truthy(state.last_body:match('"volumeId"%s*:%s*5')); assert.is_truthy(state.last_body:match('"chapterId"%s*:%s*42')); assert.is_truthy(state.last_body:match('"pageNum"%s*:%s*1'))
		assert.is_truthy(state.last_body:match('"seriesId"%s*:%s*6')); assert.is_truthy(state.last_body:match('"libraryId"%s*:%s*7'))
		state.position, state.modified, state.locator = 3, "before", "chapter-location"; local snapshot; snapshot, err = provider:pull(); is_nil(snapshot); assert.is_string(err)
		for _, request in ipairs(http.requests) do eq(0, request.options.max_redirects) end
		state = { position = 3, completed = false, modified = "before", count = 10, writes = 0, token = "token" }; provider = make("komga"); baseline, err = provider:pull(); is_nil(err); eq(3, baseline.position); eq(3, baseline.page); is_false(baseline.completed)
		result, err = provider:synchronize(baseline, 10); is_nil(err); is_true(result.written); is_true(result.remote.completed); eq(10, result.remote.position); assert.is_truthy(state.last_body:match('"page"%s*:%s*10')); eq(1, state.writes)
		state.position = nil; local unread; unread, err = provider:pull(); is_nil(err); eq(0, unread.position); eq(1, unread.page); is_false(unread.completed); eq(1, state.writes)
		state.writes, state.write_attempts, state.modified, state.position, state.completed = 0, nil, "another-reader", 3, false; result, err = provider:synchronize(baseline, 8)
		is_nil(err); is_true(result.conflict); eq("another-reader", result.remote.modified); assert(result.written ~= true); eq(0, state.write_attempts or 0); eq(0, state.writes)
		state.modified, state.position, state.completed, state.write_code = "before", 3, false, 403; result, err = provider:synchronize(baseline, 7); is_nil(result); assert.is_string(err); eq(1, state.write_attempts); eq(0, state.writes); state.write_code = nil
		http.routes = { { match = BOOK, response = { code = 302, headers = { location = "https://foreign.example/book" } } } }; local before = #http.requests
		result, err = provider:pull(); is_nil(result); assert.is_string(err); eq(before + 1, #http.requests); eq(0, state.writes)
		state.writes, state.write_attempts = 0, nil; provider = make("kavita"); state.count = 11; snapshot, err = provider:pull(); is_nil(snapshot); assert.is_string(err)
		state.count, state.position = 10, 1.5; snapshot, err = provider:pull(); is_nil(snapshot); assert.is_string(err); state.position, state.modified = 3, string.rep("x", 65); snapshot, err = provider:pull(); is_nil(snapshot); assert.is_string(err)
		state.modified, state.position = "before", 3; baseline = assert(provider:pull()); result, err = provider:synchronize(baseline, 11); is_nil(result); assert.is_string(err); eq(0, state.writes)
		routes("kavita"); state.token_raw = '{"token":"token\\r\\nX-Test: value"}'; state.position = 3; before = #http.requests; snapshot, err = provider:pull(); is_nil(snapshot); assert.is_string(err); eq(before + 1, #http.requests)
	end)
end)
