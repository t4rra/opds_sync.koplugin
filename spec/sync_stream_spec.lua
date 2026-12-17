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
