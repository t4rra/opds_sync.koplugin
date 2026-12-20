local helper = require("helper")
local lfs = require("lfs")
local eq, same, is_nil, is_true, is_table = assert.equals, assert.same, assert.is_nil, assert.is_true, assert.is_table

local CATALOG = "https://library.example.org/opds"
local CATALOG2 = "https://library.example.org/other"
local CATALOG3 = "https://library.example.org/idle"

local function loadSync(shown)
	local stubs = {
		device = { isAndroid = function() return false end, home_dir = "/home" },
		["ui/widget/buttondialog"] = { new = function(_, spec) return spec end },
		["ui/widget/infomessage"] = { new = function(_, spec) return spec end },
		["ui/trapper"] = { wrap = function(fn) fn() end },
		["ui/uimanager"] = { show = function(_, widget) shown[#shown + 1] = widget end, close = function() end, forceRePaint = function() end },
		["ui/downloadmgr"] = {},
		downloads = {
			getFiletype = function(link) return link and link.href and link.href:match("%.([^.]+)$") end,
			localPath = function(dir, name, ext) return dir .. "/" .. name .. "." .. ext end,
			downloadPendingSyncs = function() end,
		},
	}
	return helper.load("sync", stubs)
end

local function newRun(browser, force)
	return {
		servers = browser.servers or {},
		pending_syncs = browser.pending_syncs or {},
		sync_dir = browser.settings and browser.settings.sync_dir,
		force = force == true,
		server_list = {},
		mirror_results = {},
	}
end

local function entry(id, title, href)
	return { id = id, title = title, acquisitions = { { href = href or ("https://books.example.org/" .. id .. ".epub") } } }
end

describe("sync flow", function()
	before_each(helper.reset)
	after_each(helper.reset)

	it("regular fill tracks queued items per catalog and pruneTracking drops removed catalogs only", function()
		local shown = {}
		local Sync = loadSync(shown)
		local Tracking = helper.load("tracking")
		local dir = helper.tmpdir()
		local contexts = {}
		local serverA = { url = CATALOG, title = "A", sync = true, username = "user-a", password = "pass-a" }
		local serverB = { url = CATALOG2, title = "B", sync = true, username = "user-b", password = "pass-b" }
		local browser = {
			settings = { sync_dir = dir },
			servers = { serverA, serverB },
			pending_syncs = {},
			feeds = {
				[CATALOG] = { entry("a1", "Alpha"), entry("a2", "Beta") },
				[CATALOG2] = { entry("b1", "Gamma") },
			},
			getFileName = function(_, item) return item.title end,
			genItemTableFromURL = function(self, url, context)
				contexts[url] = context
				return self.feeds[url] or {}
			end,
		}

		local run = newRun(browser)
		Sync.fillPendingSyncs(browser, serverA, run)
		Sync.fillPendingSyncs(browser, serverB, run)
		eq(3, #browser.pending_syncs)
		same({ username = "user-a", password = "pass-a", basic_auth_origin = "https://library.example.org:443", sync = true }, contexts[CATALOG])
		same({ username = "user-b", password = "pass-b", basic_auth_origin = "https://library.example.org:443", sync = true }, contexts[CATALOG2])
		local manifest = Tracking.load(dir)
		eq("Alpha.epub", manifest.catalogs[CATALOG].a1.file)
		eq("Beta.epub", manifest.catalogs[CATALOG].a2.file)
		eq("Gamma.epub", manifest.catalogs[CATALOG2].b1.file)

		Tracking.track(manifest, dir, CATALOG3, { { identity = "idle1", file = dir .. "/Idle.epub" } })
		is_true(Tracking.save(dir, manifest))
		helper.write(dir .. "/Gamma.epub", "keep")
		browser.servers = { serverA, { url = CATALOG3, title = "Idle" } }
		Sync.pruneTracking(browser)
		manifest = Tracking.load(dir)
		is_table(manifest.catalogs[CATALOG]); is_nil(manifest.catalogs[CATALOG2]); is_table(manifest.catalogs[CATALOG3])
		is_true(helper.exists(dir .. "/Gamma.epub"))
	end)

	it("regular fill tracks nested subfeed books under the book identity", function()
		local Sync = loadSync({})
		local Tracking = helper.load("tracking")
		local dir = helper.tmpdir()
		local server = { url = CATALOG, title = "A", sync = true }
		local section = "https://library.example.org/section.opds"
		local browser = {
			settings = { sync_dir = dir }, servers = { server }, pending_syncs = {},
			feeds = {
				[CATALOG] = { { id = "nav-id", title = "Section", url = section, acquisitions = {} } },
				[section] = { entry("inside", "Inside") },
			},
			getFileName = function(_, item) return item.title end,
			genItemTableFromURL = function(self, url) return self.feeds[url] or {} end,
		}

		Sync.fillPendingSyncs(browser, server, newRun(browser))
		local manifest = Tracking.load(dir)
		is_table(manifest.catalogs[CATALOG].inside); is_nil(manifest.catalogs[CATALOG]["nav-id"])
		eq(1, #browser.pending_syncs); eq(dir .. "/Section.epub", browser.pending_syncs[1].file)
	end)

	it("finalizeCollections backfills only non-empty tracked files and lazily skips empty collections", function()
		local shown = {}
		local Sync = loadSync(shown)
		local Tracking = helper.load("tracking")
		local dir = helper.tmpdir()
		local keep = dir .. "/keep.epub"
		helper.write(keep, "book")
		helper.write(dir .. "/empty.epub", "")
		assert(lfs.mkdir(dir .. "/folder.epub"))
		helper.write(dir .. "/uncollected.epub", "other")
		local manifest = { version = 1, catalogs = {
			[CATALOG] = { a = { file = "keep.epub" }, b = { file = "empty.epub" }, c = { file = "folder.epub" }, d = { file = "missing.epub" } },
			[CATALOG2] = { e = { file = "missing.epub" } },
			[CATALOG3] = { f = { file = "uncollected.epub" } },
		} }
		is_true(Tracking.save(dir, manifest))
		local rc = { coll = {}, created = {}, maps = {}, writes = {} }
		function rc:addCollection(name) self.coll[name] = {}; self.created[#self.created + 1] = name end
		function rc:addItemsMultiple(map, names)
			self.maps[#self.maps + 1] = map
			for name in pairs(names) do for path in pairs(map) do self.coll[name][path] = true end end
			return 1
		end
		function rc:write(names) self.writes[#self.writes + 1] = names end
		helper.stub("readcollection", rc)
		local browser = { settings = { sync_dir = dir }, servers = {
			{ url = CATALOG, title = "Shelf A", collection = true },
			{ url = CATALOG2, title = "Shelf B", collection = true },
			{ url = CATALOG3, title = "Shelf C", collection = false },
		} }

		Sync.finalizeCollections(browser)
		same({ "Shelf A" }, rc.created)
		same({ [keep] = true }, rc.coll["Shelf A"])
		is_nil(rc.coll["Shelf B"]); is_nil(rc.coll["Shelf C"])
		eq(1, #rc.writes)
	end)

	it("mirror fill keeps shared files, updates collections and queues missing or empty targets", function()
		local shown = {}
		local Sync = loadSync(shown)
		local Tracking = helper.load("tracking")
		local dir = helper.tmpdir()
		local shared, gone, noted, kept = dir .. "/shared.epub", dir .. "/gone.epub", dir .. "/noted.epub", dir .. "/kept.epub"
		helper.write(shared, "shared"); helper.write(gone, "gone"); helper.write(noted, "noted"); helper.write(kept, "kept")
		helper.write(dir .. "/empty.epub", "")
		assert(lfs.mkdir(dir .. "/folder.epub"))
		local rc = { coll = { ["Shelf A"] = { [shared] = true, [gone] = true, [noted] = true }, Other = { [noted] = true } }, writes = {}, removed = {}, existed_at_remove = {} }
		function rc:getCollectionsWithFile(path)
			local names = {}
			for name, files in pairs(self.coll) do if files[path] then names[name] = true end end
			return names
		end
		function rc:removeItem(path, name)
			self.removed[#self.removed + 1] = path
			self.existed_at_remove[path] = helper.exists(path)
			if self.coll[name] and self.coll[name][path] then self.coll[name][path] = nil; return true end
			return false
		end
		function rc:write(names) self.writes[#self.writes + 1] = names end
		helper.stub("readcollection", rc)
		local manifest = { version = 1, catalogs = {
			[CATALOG] = { sharedA = { file = "shared.epub" }, goneA = { file = "gone.epub" }, notedA = { file = "noted.epub" } },
			[CATALOG2] = { sharedB = { file = "shared.epub" } },
		} }
		is_true(Tracking.save(dir, manifest))
		local feed = { entry("kept", "kept"), entry("new", "new"), entry("empty", "empty"), entry("folder", "folder") }
		local server = { url = CATALOG, title = "Shelf A", mirror = true, collection = true }
		local browser = {
			settings = { sync_dir = dir },
			pending_syncs = {},
			feeds = { [CATALOG] = feed },
			getFileName = function(_, item) return item.title end,
			genItemTableFromURL = function(self, url) return self.feeds[url] or {} end,
		}

		local run = newRun(browser)
		Sync.fillMirrorPendingSyncs(browser, server, run)

		is_true(helper.exists(shared)); is_true(helper.exists(noted)); is_true(helper.exists(kept)); assert.is_false(helper.exists(gone))
		local result = run.mirror_results[CATALOG]
		same({ gone }, result.deleted)
		local detached = { table.unpack(result.detached) }; table.sort(detached)
		same({ noted, shared }, detached)
		same({}, result.failed); is_nil(result.skipped)
		table.sort(rc.removed); same({ gone, noted, shared }, rc.removed)
		assert.is_true(rc.existed_at_remove[gone])
		is_nil(rc.coll["Shelf A"][shared]); is_nil(rc.coll["Shelf A"][gone]); is_nil(rc.coll["Shelf A"][noted])
		is_true(rc.coll.Other[noted]); eq(1, #rc.writes)

		local after = Tracking.load(dir)
		for _, id in ipairs({ "sharedA", "goneA", "notedA" }) do is_nil(after.catalogs[CATALOG][id]) end
		for _, id in ipairs({ "kept", "new", "empty", "folder" }) do is_table(after.catalogs[CATALOG][id]) end
		eq("shared.epub", after.catalogs[CATALOG2].sharedB.file)

		local queued = {}
		for _, item in ipairs(browser.pending_syncs) do
			queued[#queued + 1] = item.file
			eq(CATALOG, item.catalog)
		end
		table.sort(queued)
		same({ dir .. "/empty.epub", dir .. "/folder.epub", dir .. "/new.epub" }, queued)
	end)

	it("mirror fill keeps shared collection membership for another catalog with the same collection name", function()
		local Sync = loadSync({})
		local Tracking = helper.load("tracking")
		local dir = helper.tmpdir()
		local shared = dir .. "/shared.epub"; helper.write(shared, "shared")
		local rc = { coll = { Shelf = { [shared] = true } }, removed = {}, writes = {} }
		function rc:getCollectionsWithFile(path)
			local names = {}
			for name, files in pairs(self.coll) do if files[path] then names[name] = true end end
			return names
		end
		function rc:removeItem(path, name)
			self.removed[#self.removed + 1] = path
			if self.coll[name] and self.coll[name][path] then self.coll[name][path] = nil; return true end
			return false
		end
		function rc:write(names) self.writes[#self.writes + 1] = names end
		helper.stub("readcollection", rc)
		local manifest = { version = 1, catalogs = {
			[CATALOG] = { a = { file = "shared.epub" } },
			[CATALOG2] = { b = { file = "shared.epub" } },
		} }
		is_true(Tracking.save(dir, manifest))
		local serverA = { url = CATALOG, title = "Shelf", mirror = true, collection = true }
		local serverB = { url = CATALOG2, title = "Shelf", mirror = true, collection = true }
		local browser = {
			settings = { sync_dir = dir }, servers = { serverA, serverB }, pending_syncs = {},
			feeds = { [CATALOG] = { entry("other", "other") } },
			getFileName = function(_, item) return item.title end,
			genItemTableFromURL = function(self, url) return self.feeds[url] or {} end,
		}

		local run = newRun(browser)
		Sync.fillMirrorPendingSyncs(browser, serverA, run)
		is_true(helper.exists(shared)); same({}, rc.removed); is_true(rc.coll.Shelf[shared])
		local after = Tracking.load(dir)
		is_nil(after.catalogs[CATALOG].a); is_table(after.catalogs[CATALOG2].b)
		same({ shared }, run.mirror_results[CATALOG].detached)
	end)

	it("manual download records tracking and collection using click-time catalog context", function()
		local Tracking = helper.load("tracking")
		local dir = helper.tmpdir()
		local captured = {}
		helper.stub("downloads", {
			currentDir = function() return dir end,
			localPath = function(download_dir, filename, ext) return download_dir .. "/" .. filename .. "." .. ext end,
			checkDownloadFile = function(_, path, _, _, _, callback, options)
				captured.path, captured.callback, captured.options = path, callback, options
			end,
		})
		local rc = { coll = {}, writes = {}, added = {} }
		function rc:addCollection(name) self.coll[name] = {} end
		function rc:addItemsMultiple(map, names)
			for name in pairs(names) do
				for path in pairs(map) do
					self.coll[name][path] = true
					self.added[#self.added + 1] = { name, path }
				end
			end
			return 1
		end
		function rc:write(names) self.writes[#self.writes + 1] = names end
		helper.stub("readcollection", rc)
		local DownloadDialogs = helper.load("ui.download_dialogs")
		local shown = {}
		local browser = {
			settings = { sync_dir = dir },
			session = { url = CATALOG, title = "Shelf", username = "u", password = "p", collection = true, origin = "https://library.example.org:443" },
			file_downloaded_callback = function(file) shown[#shown + 1] = file end,
		}
		local item = { id = "book1", title = "Book", acquisitions = { { href = "https://books.example.org/book1.epub" } } }
		DownloadDialogs.download(browser, item, "Shelf Book", item.acquisitions[1], "epub")
		browser.session = { url = CATALOG2, title = "Other", collection = false, username = "x", password = "y", origin = "https://library.example.org:443" }
		helper.write(captured.path, "book")
		captured.callback(captured.path)
		eq(1, #shown); eq(captured.path, shown[1]); eq("https://library.example.org:443", captured.options.basic_auth_origin)
		local manifest = Tracking.load(dir)
		eq("Shelf Book.epub", manifest.catalogs[CATALOG].book1.file); is_nil(manifest.catalogs[CATALOG2])
		is_true(rc.coll.Shelf[captured.path]); eq("Shelf", rc.added[1][1]); eq(captured.path, rc.added[1][2])
	end)

	it("summary counts detached books as removed and explains why", function()
		local shown = {}
		local Sync = loadSync(shown)
		local run = {
			mirror_results = {
				[CATALOG] = { deleted = {}, detached = { "/a.epub", "/b.epub" } },
				[CATALOG2] = { deleted = { "/c.epub" }, detached = {} },
			},
			pending_syncs = {},
		}
		Sync.showSyncSummary({}, run)
		local text = shown[1].text
		is_true(text:find("Removed: 3 books", 1, true) ~= nil)
		is_true(text:find("Mirror sync: 2 books kept for another catalog or collection.", 1, true) ~= nil)

		run = { mirror_results = { [CATALOG] = { detached = { "/only.epub" } } }, pending_syncs = {} }
		Sync.showSyncSummary({}, run)
		text = shown[2].text
		is_true(text:find("Removed: 1 book", 1, true) ~= nil)
		is_true(text:find("Mirror sync: 1 book kept for another catalog or collection.", 1, true) ~= nil)
	end)
end)
