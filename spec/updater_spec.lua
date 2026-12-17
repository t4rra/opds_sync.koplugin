local helper = require("helper")
local lfs = require("lfs")
local eq, same, is_nil, is_true, is_false, match = assert.equals, assert.same, assert.is_nil, assert.is_true, assert.is_false, assert.matches

describe("lib.file removeTree", function()
	after_each(helper.reset)

	it("refuses unsafe paths without touching lfs, removes trees/files, unlinks symlinks safely and reports failures", function()
		helper.reset(); local calls = 0; local tripwire = setmetatable({}, { __index = function(_, key) return function() calls = calls + 1; error("lfs touched: " .. key) end end })
		local FileUtils = helper.load("lib.file", { ["libs/libkoreader-lfs"] = tripwire, lfs = tripwire }); local ok, err = FileUtils.removeTree(nil); is_nil(ok); assert.is_string(err)
		for _, path in ipairs({ "", "relative/x", "/", "///", "/a/../b", "/a/./b" }) do ok, err = FileUtils.removeTree(path); is_nil(ok); assert.is_string(err) end
		eq(0, calls); helper.reset(); local root = helper.tmpdir(); FileUtils = helper.load("lib.file")
		local old = root .. "/old"; helper.write(old .. "/a.txt", "a"); helper.write(old .. "/sub/b.txt", "b"); helper.mkdirp(old .. "/empty"); is_true(FileUtils.removeTree(old .. "/")); is_false(helper.exists(old))
		local zip = root .. "/old.zip"; helper.write(zip, "zip"); is_true(FileUtils.removeTree(zip)); is_false(helper.exists(zip)); is_true(FileUtils.removeTree(root .. "/missing"))
		local repo, file, tree = root .. "/repo", root .. "/keep.txt", root .. "/linked_tree"; helper.write(repo .. "/a.txt", "a"); helper.write(file, "keep"); helper.write(tree .. "/inner/x.txt", "x")
		assert(lfs.link(repo, tree .. "/link", true)); assert(lfs.link(file, root .. "/filelink", true)); assert(lfs.link(repo, root .. "/old.bak", true)); assert(lfs.link(root .. "/gone", root .. "/dangling", true))
		is_true(FileUtils.removeTree(tree)); is_false(helper.exists(tree)); eq("a", helper.read(repo .. "/a.txt")); is_true(FileUtils.removeTree(root .. "/old.bak/")); is_false(helper.exists(root .. "/old.bak")); eq("a", helper.read(repo .. "/a.txt"))
		is_true(FileUtils.removeTree(root .. "/filelink")); is_false(helper.exists(root .. "/filelink")); eq("keep", helper.read(file)); is_true(FileUtils.removeTree(root .. "/dangling")); is_false(helper.exists(root .. "/dangling"))
		local failed = root .. "/failed"; helper.write(failed .. "/a.txt", "a"); helper.write(failed .. "/sub/b.txt", "b"); helper.write(failed .. "/sub/deeper/c.txt", "c"); helper.mkdirp(failed .. "/empty")
		os.execute("chmod 555 '" .. failed .. "/sub/deeper'"); local removed, remove_err = FileUtils.removeTree(failed); os.execute("chmod 755 '" .. failed .. "/sub/deeper'")
		if removed then pending("this user can remove files from a read-only folder"); return end
		is_nil(removed); assert.is_string(remove_err); is_false(helper.exists(failed .. "/a.txt")); is_false(helper.exists(failed .. "/empty")); is_true(helper.exists(failed .. "/sub/deeper/c.txt"))
	end)
end)

describe("OTA updater", function()
	local OtaUpdater, http, archiver, decoded_json, root, plugins, plugin_dir, cache_dir, ca_file
	local ASSET_URL = "https://github.com/t4rra/opds_sync.koplugin/releases/download/v1.4.0/opds_sync.koplugin.zip"
	local H, ZIP = string.rep("a", 64), "fake-zip-bytes"
	local function header(request, name)
		for key, value in pairs(type(request) == "table" and request.raw and request.raw.headers or {}) do if key:lower() == name:lower() then return value end end
	end
	local function fake_archiver(entries)
		local archive, by_path = { entries = entries or {}, extracted = {} }, {}
		for _, entry in ipairs(archive.entries) do by_path[entry.path] = entry end
		archive.Reader = {}
		function archive.Reader:new()
			local reader = {}
			function reader:open() return true end
			function reader:iterate()
				local index = 0
				return function() index = index + 1; local entry = archive.entries[index]; if entry then return { path = entry.path, mode = entry.mode or "file", size = #(entry.content or "") } end end
			end
			function reader:extractToPath(path, destination)
				local entry = by_path[path]; if not entry then return false end; helper.write(destination, entry.content or ""); archive.extracted[#archive.extracted + 1] = path; return true
			end
			function reader:close() end; return reader
		end
		return archive
	end
	local function plugin_entries(version, overrides)
		local files = { ["opds_sync.koplugin/_meta.lua"] = 'return { name = "opdssync" }\n', ["opds_sync.koplugin/main.lua"] = "return {}\n",
			["opds_sync.koplugin/opds_sync_version.lua"] = 'return { VERSION = "' .. version .. '" }\n', ["opds_sync.koplugin/services/new_module.lua"] = "return 1\n" }
		for path, content in pairs(overrides or {}) do files[path] = content end
		local entries, paths = { { path = "opds_sync.koplugin/", mode = "directory" } }, {}
		for path, content in pairs(files) do if content ~= false then paths[#paths + 1] = path end end; table.sort(paths)
		for _, path in ipairs(paths) do entries[#entries + 1] = { path = path, content = files[path] } end; return entries
	end
	local function install_old_plugin()
		helper.write(plugin_dir .. "/_meta.lua", 'return { name = "opdssync" }\n'); helper.write(plugin_dir .. "/main.lua", "return {}\n"); helper.write(plugin_dir .. "/opds_sync_version.lua", 'return { VERSION = "1.3.1" }\n')
	end
	local function make_updater(overrides)
		local deps = { plugin_dir = plugin_dir, cache_dir = cache_dir, current_version = "1.3.1", archiver = archiver, sha256 = function() return H end,
			json_decode = function() return decoded_json end, free_space = function() return 1024 * 1024 * 1024 end, koreader_supports = function() return true end, ca_file = ca_file }
		for key, value in pairs(overrides or {}) do deps[key] = value end
		local ota, err = OtaUpdater.new(deps); assert(ota, err); return ota
	end
	local function release(overrides)
		local value = { version = "1.4.0", tag = "v1.4.0", name = "1.4.0", notes = "", html_url = "https://github.com/x/y", asset_url = ASSET_URL, asset_size = #ZIP, digest = H }
		for key, item in pairs(overrides or {}) do value[key] = item == false and nil or item end; return value
	end
	local function raw_release(tag, assets, overrides)
		local value = { tag_name = tag, name = "1.4.0", body = "notes", html_url = "https://github.com/x/y", draft = false, prerelease = false,
			assets = assets or { { name = "opds_sync.koplugin.zip", size = 10, digest = "sha256:" .. H, browser_download_url = ASSET_URL } } }
		for key, item in pairs(overrides or {}) do value[key] = item == false and nil or item end; return value
	end
	before_each(function()
		helper.reset(); root = helper.tmpdir(); plugins = root .. "/plugins"; plugin_dir = plugins .. "/opds_sync.koplugin"; cache_dir = root .. "/cache"; ca_file = root .. "/ca-bundle.crt"
		helper.mkdirp(plugins); helper.mkdirp(cache_dir); helper.write(ca_file, "test bundle\n"); install_old_plugin(); http = helper.fake_http(); http:on(ASSET_URL, { code = 200, body = ZIP })
		decoded_json = raw_release("v1.4.0"); archiver = fake_archiver(plugin_entries("1.4.0")); OtaUpdater = helper.load("updater", { ["net.http"] = http }); OtaUpdater.restart_pending = false
	end)
	after_each(helper.reset)

	it("allows only GitHub hosts and validates release metadata, assets, digests and sizes", function()
		for _, host in ipairs({ "github.com", "api.github.com", "objects.githubusercontent.com" }) do is_true(OtaUpdater.isAllowedHost(host)) end
		for _, host in ipairs({ "evil.com", "github.com.evil.com", "x.githubusercontent.com.evil.com" }) do is_false(OtaUpdater.isAllowedHost(host)) end
		local E, parsed, err = OtaUpdater.Errors; parsed, err = OtaUpdater.parseRelease(nil); is_nil(parsed); eq(E.BAD_RESPONSE, err)
		for _, bad in ipairs({ {}, raw_release("nightly"), raw_release("v1.4.0", nil, { draft = true }), raw_release("v1.4.0", nil, { prerelease = true }) }) do parsed, err = OtaUpdater.parseRelease(bad); is_nil(parsed); eq(E.BAD_RESPONSE, err) end
		parsed, err = OtaUpdater.parseRelease(raw_release("v1.4.0", { { name = "opds_sync.koplugin.zip", size = 10, digest = "sha256:" .. H:upper(), browser_download_url = ASSET_URL } }))
		is_nil(err); same({ version = "1.4.0", tag = "v1.4.0", asset_url = ASSET_URL, asset_size = 10, digest = H }, { version = parsed.version, tag = parsed.tag, asset_url = parsed.asset_url, asset_size = parsed.asset_size, digest = parsed.digest })
		parsed, err = OtaUpdater.parseRelease(raw_release("v1.4.0", { { name = "other.zip", browser_download_url = ASSET_URL } }, { html_url = false })); eq(E.NO_ASSET, err); eq("1.4.0", parsed.version); eq(OtaUpdater.RELEASES_URL, parsed.html_url)
		parsed, err = OtaUpdater.parseRelease(raw_release("v1.4.0", { { name = "opds_sync.koplugin.zip", size = OtaUpdater.MAX_ASSET_SIZE + 1, browser_download_url = ASSET_URL } })); eq(E.NO_DIGEST, err); assert.is_table(parsed)
		for _, digest in ipairs({ "sha256:abc", "md5:" .. H }) do local p, e = OtaUpdater.parseRelease(raw_release("v1.4.0", { { name = "opds_sync.koplugin.zip", size = 10, digest = digest, browser_download_url = ASSET_URL } })); assert.is_table(p); eq(E.NO_DIGEST, e) end
		local sidecar = ASSET_URL .. ".sha256"; parsed, err = OtaUpdater.parseRelease(raw_release("v1.4.0", { { name = "opds_sync.koplugin.zip", size = 10, browser_download_url = ASSET_URL }, { name = "opds_sync.koplugin.zip.sha256", browser_download_url = sidecar } }))
		is_nil(err); eq(sidecar, parsed.sidecar_url)
		parsed, err = OtaUpdater.parseRelease(raw_release("v1.4.0", { { name = "opds_sync.koplugin.zip", size = OtaUpdater.MAX_ASSET_SIZE + 1, digest = "sha256:" .. H, browser_download_url = ASSET_URL } })); eq(E.TOO_LARGE, err); assert.is_table(parsed)
	end)

	it("checks GitHub with ETag, status and error handling", function()
		local E = OtaUpdater.Errors; local function respond(response) http.routes = { { url = OtaUpdater.LATEST_URL, response = response } } end
		respond({ code = 304 }); local result, err = make_updater():check({ etag = '"e0"' }); is_nil(err); eq("not_modified", result.status); eq('"e0"', result.etag); eq('"e0"', header(http.requests[#http.requests], "If-None-Match"))
		decoded_json = raw_release("v1.3.1"); respond({ code = 200, headers = { etag = '"e1"' } }); result, err = make_updater():check(); is_nil(err); eq("up_to_date", result.status); eq('"e1"', result.etag)
		decoded_json = raw_release("v1.4.0"); result, err = make_updater():check({ skipped_version = "1.4.0" }); is_nil(err); eq("skipped", result.status)
		result, err = make_updater():check(); is_nil(err); eq("update", result.status); eq("1.4.0", result.release.version); eq(H, result.release.digest)
		respond({ code = 403, headers = { ["x-ratelimit-remaining"] = "0", ["x-ratelimit-reset"] = "1700000000" } }); local reset; result, err, reset = make_updater():check(); is_nil(result); eq(E.RATE_LIMITED, err); eq(1700000000, reset)
		respond({ code = 500 }); result, err = make_updater():check(); is_nil(result); eq(E.HTTP_ERROR, err)
		respond({ code = 200, body = "not json" }); result, err = make_updater({ json_decode = function() error("bad json") end }):check(); is_nil(result); eq(E.BAD_RESPONSE, err)
		decoded_json = raw_release("v1.4.0", { { name = "other.zip", browser_download_url = ASSET_URL } }); respond({ code = 200 }); local local_release
		result, err, local_release = make_updater():check(); is_nil(result); eq(E.NO_ASSET, err); eq("1.4.0", local_release.version)
		respond({ code = 500 }); result, err = make_updater({ ca_file = root .. "/missing.crt" }):check(); is_nil(result); eq(E.TLS, err)
	end)

	it("validates install paths and only removes paths it owns", function()
		local E = OtaUpdater.Errors
		for _, path in ipairs({ "relative/opds_sync.koplugin", "/", "/plugins", "/a/../opds_sync.koplugin", 42 }) do local ota, err = OtaUpdater.new({ plugin_dir = path, cache_dir = cache_dir }); is_nil(ota); eq(E.BAD_INSTALL_PATH, err) end
		local ota, err = OtaUpdater.new({ plugin_dir = plugin_dir, cache_dir = "relative/cache" }); is_nil(ota); eq(E.BAD_INSTALL_PATH, err); ota = make_updater(); eq(plugin_dir .. ".new", ota.staging_dir); eq(plugin_dir .. ".bak", ota.backup_dir)
		for _, path in ipairs({ plugin_dir, plugins, root }) do assert.has_error(function() ota:removeOwned(path) end) end
		eq("directory", helper.mode(plugin_dir)); helper.write(ota.download_path, "zip"); is_true(ota:removeOwned(ota.download_path)); is_false(helper.exists(ota.download_path))
	end)

	it("runs preflight checks for dev installs, symlinks, missing archiver, low space and read-only folders", function()
		local E = OtaUpdater.Errors; local ota = make_updater(); is_false(ota:isDevInstall()); helper.mkdirp(plugin_dir .. "/.git"); is_true(ota:isDevInstall())
		local ok, err = ota:preflight(release()); is_nil(ok); eq(E.DEV_INSTALL, err); is_nil(helper.mode(ota.staging_dir)); is_true(ota:preflight(release(), { allow_dev = true })); ota:cleanup(); is_nil(helper.mode(ota.staging_dir)); assert(lfs.rmdir(plugin_dir .. "/.git"))
		local checkout = root .. "/checkout.koplugin"; assert(os.rename(plugin_dir, checkout)); assert(lfs.link(checkout, plugin_dir, true)); eq("link", helper.mode(plugin_dir)); local linked = make_updater(); is_true(linked:isDevInstall())
		ok, err = linked:preflight(release()); is_nil(ok); eq(E.DEV_INSTALL, err); eq("link", helper.mode(plugin_dir)); eq("directory", lfs.attributes(checkout, "mode")); assert(os.remove(plugin_dir)); assert(os.rename(checkout, plugin_dir))
		helper.stub("ffi/archiver", false); local missing = make_updater({ archiver = false }); local missing_ok, missing_err = missing:preflight(release()); is_nil(missing_ok); eq(E.ARCHIVE_UNSUPPORTED, missing_err)
		local low = make_updater({ free_space = function() return 10 end }); local low_detail, low_ok; low_ok, missing_err, low_detail = low:preflight(release()); is_nil(low_ok); eq(E.LOW_SPACE, missing_err); eq(#ZIP * OtaUpdater.SPACE_FACTOR, low_detail)
		local ro = make_updater(); os.execute("chmod 555 '" .. plugins .. "'"); local ro_ok, ro_err = ro:preflight(release()); os.execute("chmod 755 '" .. plugins .. "'")
		if ro_ok then pcall(function() ro:removeOwned(ro.staging_dir) end); pending("running as root: permissions are not enforced"); return end; is_nil(ro_ok); eq(E.READ_ONLY, ro_err)
	end)

	it("rejects wrong size, digest and archive entries before changing the plugin, then validates staged trees", function()
		local E = OtaUpdater.Errors
		local function assert_untouched(ota)
			match('"1.3.1"', helper.read(plugin_dir .. "/opds_sync_version.lua")); is_nil(helper.mode(ota.staging_dir)); is_nil(helper.mode(plugin_dir .. ".bak")); is_false(helper.exists(ota.download_path)); is_false(OtaUpdater.restart_pending)
		end
		local ota = make_updater(); local ok, err = ota:install(release({ asset_size = #ZIP + 1 })); is_nil(ok); eq(E.DIGEST_MISMATCH, err); assert_untouched(ota)
		ota = make_updater({ sha256 = function() return string.rep("b", 64) end }); ok, err = ota:install(release()); is_nil(ok); eq(E.DIGEST_MISMATCH, err); assert_untouched(ota)
		archiver = fake_archiver(plugin_entries("1.4.0", { ["opds_sync.koplugin/../escaped.lua"] = "x\n" })); ota = make_updater(); ok, err = ota:install(release())
		is_nil(ok); eq(E.INVALID_ARCHIVE, err); eq(0, #archiver.extracted); is_false(helper.exists(plugins .. "/escaped.lua")); assert_untouched(ota)
		for _, case in ipairs({ { entries = plugin_entries("1.3.9"), err = E.VALIDATION_FAILED, detail = "version" },
			{ entries = plugin_entries("1.4.0", { ["opds_sync.koplugin/main.lua"] = false }), err = E.VALIDATION_FAILED, detail = "main.lua" },
			{ entries = plugin_entries("1.4.0", { ["opds_sync.koplugin/opds_sync_version.lua"] = 'return { VERSION = "1.4.0", MIN_KOREADER = "v2099.01" }\n' }),
				err = E.KOREADER_TOO_OLD, detail = "v2099.01", deps = { koreader_supports = function() return false end } } }) do
			archiver = fake_archiver(case.entries); local case_ok, case_err, detail = make_updater(case.deps):install(release()); is_nil(case_ok); eq(case.err, case_err)
			assert.is_truthy(type(detail) == "string" and detail:find(case.detail, 1, true)); match('"1.3.1"', helper.read(plugin_dir .. "/opds_sync_version.lua")); is_nil(helper.mode(plugin_dir .. ".new")); is_false(helper.exists(cache_dir .. "/opds_sync.koplugin.zip"))
		end
	end)

	it("installs verified archives, cleans staging/zip and keeps old backup", function()
		local ota = make_updater(); local ok, err = ota:install(release()); is_true(ok); is_nil(err); match('"1.4.0"', helper.read(plugin_dir .. "/opds_sync_version.lua"))
		eq("return 1\n", helper.read(plugin_dir .. "/services/new_module.lua")); match('"1.3.1"', helper.read(plugin_dir .. ".bak/opds_sync_version.lua"))
		is_nil(helper.mode(plugin_dir .. ".new")); is_false(helper.exists(cache_dir .. "/opds_sync.koplugin.zip")); is_true(OtaUpdater.restart_pending)
	end)

	it("puts the plugin back when the staged copy cannot be moved in", function()
		local E, renames = OtaUpdater.Errors, {}
		local failing = make_updater({ rename = function(from, to)
			renames[#renames + 1] = from .. " -> " .. to; if from == plugin_dir .. ".new" then return nil, "fake rename failure" end; return os.rename(from, to)
		end })
		local ok, err = failing:install(release()); is_nil(ok); eq(E.SWAP_FAILED, err); same({ plugin_dir .. " -> " .. plugin_dir .. ".bak", plugin_dir .. ".new -> " .. plugin_dir, plugin_dir .. ".bak -> " .. plugin_dir }, renames)
		match('"1.3.1"', helper.read(plugin_dir .. "/opds_sync_version.lua")); is_nil(helper.mode(plugin_dir .. ".new")); is_nil(helper.mode(plugin_dir .. ".bak")); is_false(OtaUpdater.restart_pending)
	end)

	it("refuses rollback without backup, rolls back keeping newer backup, cleans up and resolves digests first", function()
		local E, ota = OtaUpdater.Errors, make_updater(); is_false(ota:hasBackup()); local rb_ok, rb_err = ota:rollback(); is_nil(rb_ok); eq(E.NO_BACKUP, rb_err); eq("directory", helper.mode(plugin_dir))
		is_true(ota:install(release())); OtaUpdater.restart_pending = false; is_true(ota:hasBackup()); is_true(ota:rollback()); match('"1.3.1"', helper.read(plugin_dir .. "/opds_sync_version.lua")); match('"1.4.0"', helper.read(plugin_dir .. ".bak/opds_sync_version.lua"))
		is_nil(helper.mode(plugin_dir .. ".new")); is_true(OtaUpdater.restart_pending); local clean = make_updater(); helper.write(clean.staging_dir .. "/x.lua", "x"); helper.write(clean.backup_dir .. "/_meta.lua", "return {}")
		helper.write(clean.download_path, "partial"); clean:cleanup(); is_false(helper.exists(clean.staging_dir)); is_false(helper.exists(clean.download_path)); eq("file", helper.mode(clean.backup_dir .. "/_meta.lua")); eq("directory", helper.mode(plugin_dir))
		http.requests = {}; local digest, digest_err = make_updater():fetch(release({ digest = false })); is_nil(digest); eq(E.NO_DIGEST, digest_err); eq(0, #http.requests)
	end)
end)
