local helper = require("helper")
local lfs = require("lfs")
local eq, same, is_nil, is_true, is_false, is_table = assert.equals, assert.same, assert.is_nil, assert.is_true, assert.is_false, assert.is_table

local CATALOG = "https://library.example.org/opds"
local CATALOG2 = "https://library.example.org/other"
local CATALOG3 = "https://library.example.org/solo"
local function fresh(name, stubs) helper.reset(); return helper.load(name, stubs or {}) end
local function tracked(ids, files)
	local manifest = { version = 1, catalogs = { [CATALOG] = {} } }
	for i, id in ipairs(ids) do manifest.catalogs[CATALOG][id] = { file = files[i] } end
	return manifest
end

describe("tracking", function()
	after_each(helper.reset)

	it("normalizes dirs, round-trips wrapper/legacy manifests, backs up atomically and recovers corrupt files", function()
		local Tracking, dir = fresh("tracking"), helper.tmpdir()
		eq(".opds_sync_mirror.lua", Tracking.MANIFEST_NAME); eq(1, Tracking.MANIFEST_VERSION)
		eq("/sync", Tracking.normalizeDir("/sync///")); eq("/", Tracking.normalizeDir("////")); eq("/", Tracking.normalizeDir(nil))
		eq("/sync/" .. Tracking.MANIFEST_NAME, Tracking.manifestPath("/sync/")); eq("/" .. Tracking.MANIFEST_NAME, Tracking.manifestPath("/")); same({ version = 1, catalogs = {} }, Tracking.load(dir))
		local manifest = Tracking.load(dir)
		eq(1, Tracking.track(manifest, dir, CATALOG, { { identity = "a", file = dir .. "/a.epub" } }))
		is_true(Tracking.save(dir, manifest)); eq("a.epub", Tracking.load(dir).catalogs[CATALOG].a.file)
		helper.write(Tracking.manifestPath(dir), 'return { data = { version = 1, catalogs = { ["' .. CATALOG .. '"] = { legacy = { file = "legacy.epub" } } } } }')
		eq("legacy.epub", Tracking.load(dir).catalogs[CATALOG].legacy.file); is_true(Tracking.save(dir, manifest)); is_true(helper.exists(Tracking.manifestPath(dir) .. ".old"))
		helper.write(Tracking.manifestPath(dir), "not lua{{{"); eq("legacy.epub", Tracking.load(dir).catalogs[CATALOG].legacy.file)
		os.remove(Tracking.manifestPath(dir)); os.remove(Tracking.manifestPath(dir) .. ".old"); helper.write(Tracking.manifestPath(dir), "not lua{{{")
		same({ version = 1, catalogs = {} }, Tracking.load(dir)); os.remove(Tracking.manifestPath(dir)); assert(lfs.mkdir(Tracking.manifestPath(dir)))
		is_false(Tracking.save(dir, { version = 1, catalogs = {} }))
	end)

	it("resolves canonical paths and tracks valid items with relative/absolute storage and change counts", function()
		local Tracking, dir = fresh("tracking"), helper.tmpdir(); local outside = helper.tmpdir()
		eq("id", Tracking.identity({ id = "id" }, { href = "u" })); eq("u", Tracking.identity({ id = "" }, { href = "u" })); eq("u", Tracking.identity({}, { href = "u" })); is_nil(Tracking.identity({ id = 7 }, {}))
		local path, inside = Tracking.resolve(dir, "sub/./a.epub"); eq(dir .. "/sub/a.epub", path); is_true(inside)
		path, inside = Tracking.resolve(dir, dir .. "//sub//./a.epub"); eq(dir .. "/sub/a.epub", path); is_true(inside)
		path, inside = Tracking.resolve(dir, outside .. "/a.epub"); eq(outside .. "/a.epub", path); is_false(inside)
		path, inside = Tracking.resolve(dir, dir .. "-x/a.epub"); eq(dir .. "-x/a.epub", path); is_false(inside)
		path, inside = Tracking.resolve(dir, dir); eq(dir, path); is_false(inside)
		is_nil(Tracking.resolve(dir, "sub/../a.epub")); is_nil(Tracking.resolve(dir, "../a.epub")); is_nil(Tracking.resolve(dir, "")); is_nil(Tracking.resolve(dir, nil))
		path, inside = Tracking.resolve("/", outside .. "/a.epub"); eq(outside .. "/a.epub", path); is_true(inside)
		path, inside = Tracking.resolve("/", "tmp/./a.epub"); eq("/tmp/a.epub", path); is_true(inside)
		path, inside = Tracking.resolve("/", "/"); eq("/", path); is_false(inside)
		path, inside = Tracking.resolve("/", "."); eq("/", path); is_false(inside)
		local manifest = {}
		eq(1, Tracking.track(manifest, dir, CATALOG, { { identity = "dup", file = dir .. "/sub/in.epub" }, { identity = "dup", file = dir .. "//sub/./in.epub" } }))
		eq("sub/in.epub", manifest.catalogs[CATALOG].dup.file)
		eq(0, Tracking.track(manifest, dir, CATALOG, { { identity = "dup", file = dir .. "/sub/in.epub" } }))
		eq(1, Tracking.track(manifest, dir, CATALOG, { { identity = "dup", file = dir .. "/next.epub" } }))
		eq("next.epub", manifest.catalogs[CATALOG].dup.file)
		eq(4, Tracking.track(manifest, dir, CATALOG, {
			{ identity = "in", file = dir .. "/sub/in.epub" },
			{ identity = "out", file = outside .. "/out.epub" },
			{ identity = "abs", file = outside .. "//./out.epub" },
			{ identity = "sib", file = dir .. "-x/sib.epub" },
			{ identity = "up", file = "../escape.epub" }, { file = dir .. "/no-id.epub" }, { identity = "no-file" },
			{ identity = 7, file = dir .. "/bad.epub" }, { identity = "", file = dir .. "/bad.epub" }, "not a table",
		}))
		local catalog = manifest.catalogs[CATALOG]
		eq("sub/in.epub", catalog["in"].file); eq(outside .. "/out.epub", catalog.out.file); eq(outside .. "/out.epub", catalog.abs.file); eq(dir .. "-x/sib.epub", catalog.sib.file)
		for _, id in ipairs({ "up", "no-id", "no-file", 7, "" }) do is_nil(catalog[id]) end
		local invalid = { version = 1, catalogs = {} }
		eq(0, Tracking.track(invalid, dir, CATALOG, { { identity = "up", file = "../x.epub" }, { file = "x.epub" }, "bad" }))
		is_nil(next(invalid.catalogs[CATALOG]))
		eq(0, Tracking.track(nil, dir, CATALOG, {})); eq(0, Tracking.track({}, dir, "", {}))
	end)

	it("lists deduped tracked files, finds other-catalog owners, prunes catalogs and records downloads", function()
		local Tracking, dir = fresh("tracking"), helper.tmpdir(); local outside = helper.tmpdir()
		local manifest = { version = 1, catalogs = {
			[CATALOG] = { a = { file = "a.epub" }, dup = { file = dir .. "//./a.epub" }, out = { file = outside .. "/out.epub" }, rel = { file = outside .. "/./out.epub" }, bad = { file = "../bad.epub" }, empty = {} },
			[CATALOG2] = { shared = { file = dir .. "/shared.epub" } },
			[CATALOG3] = { solo = { file = "solo.epub" } },
		} }
		manifest.catalogs[CATALOG].shared = { file = "shared.epub" }
		local expected_files = { dir .. "/a.epub", dir .. "/shared.epub", outside .. "/out.epub" }; table.sort(expected_files)
		same(expected_files, Tracking.files(manifest, dir, CATALOG))
		is_true(Tracking.isTrackedByOther(manifest, dir, CATALOG, dir .. "/shared.epub"))
		is_true(Tracking.isTrackedByOther(manifest, dir, CATALOG2, dir .. "/./shared.epub")); is_false(Tracking.isTrackedByOther(manifest, dir, CATALOG3, dir .. "/solo.epub"))
		is_false(Tracking.isTrackedByOther(manifest, dir, CATALOG3, "../shared.epub")); is_false(Tracking.isTrackedByOther(manifest, dir, CATALOG3, nil))
		is_false(Tracking.recordDownload(nil, CATALOG, "a", dir .. "/a.epub"))
		local notdir = dir .. "/notdir"; helper.write(notdir, "x"); is_false(Tracking.recordDownload(notdir, CATALOG, "a", dir .. "/a.epub"))
		is_false(Tracking.recordDownload(dir, "", "a", dir .. "/a.epub")); is_false(Tracking.recordDownload(dir, CATALOG, "", dir .. "/a.epub"))
		is_false(Tracking.recordDownload(dir, CATALOG, 7, dir .. "/a.epub")); is_false(Tracking.recordDownload(dir, CATALOG, "a", "../a.epub")); is_false(Tracking.recordDownload(dir, CATALOG, "a", ""))
		is_true(Tracking.recordDownload(dir, CATALOG, "a", dir .. "/a.epub")); eq("a.epub", Tracking.load(dir).catalogs[CATALOG].a.file)
		is_false(helper.exists(Tracking.manifestPath(dir) .. ".old"))
		is_true(Tracking.recordDownload(dir, CATALOG, "a", dir .. "/./a.epub")); is_false(helper.exists(Tracking.manifestPath(dir) .. ".old"))
		is_true(Tracking.recordDownload(dir, CATALOG, "a", dir .. "/b.epub")); eq("b.epub", Tracking.load(dir).catalogs[CATALOG].a.file); is_true(helper.exists(Tracking.manifestPath(dir) .. ".old"))
		is_true(Tracking.recordDownload(dir, CATALOG, "out", outside .. "/o.epub")); eq(outside .. "/o.epub", Tracking.load(dir).catalogs[CATALOG].out.file)
		local missing_dir = helper.tmpdir(); assert(lfs.mkdir(Tracking.manifestPath(missing_dir)))
		is_false(Tracking.recordDownload(missing_dir, CATALOG, "a", missing_dir .. "/a.epub"))
		local pruned = Tracking.prune(manifest, { [CATALOG] = true })
		same({ CATALOG2, CATALOG3 }, pruned); is_table(manifest.catalogs[CATALOG]); is_nil(manifest.catalogs[CATALOG2]); is_nil(manifest.catalogs[CATALOG3])
		same({}, Tracking.prune(manifest, { [CATALOG] = true }))
	end)
end)

describe("mirror", function()
	after_each(helper.reset)

	it("reconciles only tracked files safely, supports root dir and skipped values", function()
		local Mirror, dir = fresh("mirror"), helper.tmpdir(); local outside = helper.tmpdir()
		helper.write(dir .. "/gone.epub", "gone"); helper.write(dir .. "/kept.epub", "kept"); helper.write(dir .. "/mine.epub", "untracked")
		local manifest = tracked({ "gone", "kept" }, { "gone.epub", "kept.epub" }); local result = Mirror.reconcile(dir, manifest, CATALOG, { kept = true })
		same({ dir .. "/gone.epub" }, result.deleted); same({}, result.detached); eq(0, result.missing); same({}, result.failed); eq(0, result.refused); is_nil(result.skipped)
		is_false(helper.exists(dir .. "/gone.epub")); is_true(helper.exists(dir .. "/kept.epub")); is_true(helper.exists(dir .. "/mine.epub")); is_nil(manifest.catalogs[CATALOG].gone); is_table(manifest.catalogs[CATALOG].kept)
		helper.write(dir .. "/still.epub", "x"); manifest = tracked({ "still" }, { "still.epub" }); result = Mirror.reconcile(dir, manifest, CATALOG, {})
		eq("empty", result.skipped); is_true(helper.exists(dir .. "/still.epub")); is_table(manifest.catalogs[CATALOG].still)
		eq("invalid", Mirror.reconcile(dir, {}, CATALOG, { other = true }).skipped)
		manifest = tracked({ "ghost", "folder" }, { "ghost.epub", "folder.epub" }); assert(lfs.mkdir(dir .. "/folder.epub")); result = Mirror.reconcile(dir, manifest, CATALOG, { other = true })
		eq(2, result.missing); same({}, result.deleted); eq("directory", lfs.attributes(dir .. "/folder.epub", "mode")); is_nil(manifest.catalogs[CATALOG].ghost); is_nil(manifest.catalogs[CATALOG].folder)
		helper.write(dir .. "/target.epub", "target"); assert(lfs.link(dir .. "/target.epub", dir .. "/link.epub", true)); manifest = tracked({ "link" }, { "link.epub" })
		result = Mirror.reconcile(dir, manifest, CATALOG, { other = true }); same({ dir .. "/link.epub" }, result.deleted); is_true(helper.exists(dir .. "/target.epub"))
		helper.write(dir .. "/locked.epub", "locked"); manifest = tracked({ "locked" }, { "locked.epub" }); local original_remove = os.remove
		helper.global("os", { remove = function(path) if path == dir .. "/locked.epub" then return nil, "denied" end; return original_remove(path) end })
		local ok; ok, result = pcall(Mirror.reconcile, dir, manifest, CATALOG, { other = true }); is_true(ok); same({ { file = dir .. "/locked.epub" } }, result.failed)
		same({}, result.deleted); same({}, result.detached); is_table(manifest.catalogs[CATALOG].locked); is_true(helper.exists(dir .. "/locked.epub"))
		helper.global("os", { remove = original_remove })
		helper.write(outside .. "/outside.epub", "outside"); helper.write(dir .. "/kept.epub", "kept")
		manifest = tracked({ "rel", "abs", "dot", "sib", "nofile", "empty" }, { "../" .. outside:match("[^/]+$") .. "/outside.epub", outside .. "/outside.epub", "sub/./../kept.epub", dir .. "-sibling/outside.epub", nil, "" })
		result = Mirror.reconcile(dir, manifest, CATALOG, { other = true }); eq(4, result.refused); eq(2, result.missing); same({}, result.deleted); eq("outside", helper.read(outside .. "/outside.epub")); eq("kept", helper.read(dir .. "/kept.epub"))
		for _, id in ipairs({ "rel", "abs", "dot", "sib" }) do is_table(manifest.catalogs[CATALOG][id]) end
		is_nil(manifest.catalogs[CATALOG].nofile or manifest.catalogs[CATALOG].empty)
		local root_manifest = { version = 1, catalogs = { [CATALOG] = { gone = { file = outside .. "/outside.epub" }, ghost = { file = outside .. "/ghost.epub" } } } }
		result = Mirror.reconcile("/", root_manifest, CATALOG, { other = true }); same({ outside .. "/outside.epub" }, result.deleted); eq(1, result.missing); is_false(helper.exists(outside .. "/outside.epub"))
		is_nil(root_manifest.catalogs[CATALOG].gone); is_nil(root_manifest.catalogs[CATALOG].ghost)
	end)

	it("detaches shared files kept by another catalog and deletes them once no longer kept", function()
		local Mirror, Tracking, dir = fresh("mirror"), helper.load("tracking"), helper.tmpdir()
		helper.write(dir .. "/shared.epub", "shared")
		local manifest = { version = 1, catalogs = { [CATALOG] = { x = { file = "shared.epub" } }, [CATALOG2] = { y = { file = dir .. "//shared.epub" } } } }
		local function keep(path) return Tracking.isTrackedByOther(manifest, dir, CATALOG, path) end
		local result = Mirror.reconcile(dir, manifest, CATALOG, { other = true }, keep)
		same({ dir .. "/shared.epub" }, result.detached); same({}, result.deleted); same({}, result.failed); eq(0, result.refused); eq(0, result.missing); is_nil(result.skipped)
		is_true(helper.exists(dir .. "/shared.epub")); is_nil(manifest.catalogs[CATALOG].x); is_table(manifest.catalogs[CATALOG2].y)
		result = Mirror.reconcile(dir, manifest, CATALOG2, { other = true }, function() return false end)
		same({ dir .. "/shared.epub" }, result.deleted); same({}, result.detached); is_false(helper.exists(dir .. "/shared.epub")); is_nil(manifest.catalogs[CATALOG2].y)
		result = Mirror.reconcile(dir, manifest, CATALOG2, { other = true }, keep)
		is_nil(result.skipped); same({}, result.deleted); same({}, result.detached)
	end)

	it("calls keep_file only for existing safe paths and survives its errors", function()
		local Mirror, dir = fresh("mirror"), helper.tmpdir(); local outside = helper.tmpdir()
		helper.write(dir .. "/kept.epub", "kept"); helper.write(dir .. "/boom.epub", "boom"); helper.write(outside .. "/out.epub", "out")
		assert(lfs.mkdir(dir .. "/folder.epub"))
		local manifest = tracked({ "kept", "boom", "missing", "folder", "outside", "up" },
			{ "kept.epub", "boom.epub", "missing.epub", "folder.epub", outside .. "/out.epub", "../escape.epub" })
		local called = {}
		local function keep(path)
			called[#called + 1] = path
			if path == dir .. "/boom.epub" then error("keep failed") end
			return true
		end
		local result = Mirror.reconcile(dir, manifest, CATALOG, { other = true }, keep)
		local detached = { table.unpack(result.detached) }; table.sort(detached); table.sort(called)
		same({ dir .. "/boom.epub", dir .. "/kept.epub" }, called); same({ dir .. "/boom.epub", dir .. "/kept.epub" }, detached)
		same({}, result.deleted); same({}, result.failed); eq(2, result.missing); eq(2, result.refused); is_nil(result.skipped)
		is_true(helper.exists(dir .. "/kept.epub")); is_true(helper.exists(dir .. "/boom.epub")); is_true(helper.exists(outside .. "/out.epub"))
		is_nil(manifest.catalogs[CATALOG].kept); is_nil(manifest.catalogs[CATALOG].boom); is_nil(manifest.catalogs[CATALOG].missing); is_nil(manifest.catalogs[CATALOG].folder)
		is_table(manifest.catalogs[CATALOG].outside); is_table(manifest.catalogs[CATALOG].up)
	end)
end)

describe("downloads pure helpers", function()
	local Downloads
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
		Downloads = helper.load("downloads", stubs)
	end)
	after_each(helper.reset)

	it("builds local paths and derives file extensions from href/MIME", function()
		local sync_browser = { sync = true, settings = { sync_dir = "/sync" } }
		eq("/sync/Dune.epub", Downloads.localPath(sync_browser, "Dune", "EPUB")); eq("/sync/AC_DC.epub", Downloads.localPath(sync_browser, "AC/DC", "epub"))
		local browser = { sync = false, settings = {} }
		eq("/books/Dune.epub", Downloads.localPath(browser, "Dune", "EPUB"))
		helper.global("G_reader_settings", { readSetting = function(_, key) if key == "download_dir" then return "/" end end }); eq("/Dune.epub", Downloads.localPath(browser, "Dune", "epub"))
		eq("epub", Downloads.getFiletype({ href = "https://x/dune.epub", type = "application/pdf" })); eq("pdf", Downloads.getFiletype({ href = "https://x/download/42", type = "application/pdf" }))
		eq("cbr", Downloads.getFiletype({ href = "https://x/download/42", type = "application/x-cbr" })); is_nil(Downloads.getFiletype({ href = "https://x/download/42", type = "application/zip" }))
	end)
end)
