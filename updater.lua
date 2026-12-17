-- In-app updater: checks GitHub's latest stable release, verifies its zip, stages it and swaps it in.
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local Archive = require("lib.archive")
local FileUtils = require("lib.file")
local Http = require("net.http")
local Semver = require("lib.semver")
local Tls = require("lib.tls")

local OtaUpdater = {
	restart_pending = false,
	REPOSITORY = "t4rra/opds_sync.koplugin",
	ASSET_NAME = "opds_sync.koplugin.zip",
	ARCHIVE_PREFIX = "opds_sync.koplugin",
	MAX_ASSET_SIZE = 16 * 1024 * 1024,
	MAX_API_BYTES = 1024 * 1024,
	MAX_REDIRECTS = 4,
	SPACE_FACTOR = 3,
	CA_FILE = "data/ca-bundle.crt",
	REQUIRED_FILES = { "_meta.lua", "main.lua", "opds_sync_version.lua" },
}

OtaUpdater.LATEST_URL = "https://api.github.com/repos/" .. OtaUpdater.REPOSITORY .. "/releases/latest"
OtaUpdater.RELEASES_URL = "https://github.com/" .. OtaUpdater.REPOSITORY .. "/releases/latest"
OtaUpdater.SIDECAR_NAME = OtaUpdater.ASSET_NAME .. ".sha256"

local E = setmetatable({}, { __index = function(_, name) return name end })
OtaUpdater.Errors = E

function OtaUpdater.isAllowedHost(host)
	return host == "github.com" or host == "api.github.com"
		or host:match("^[%w%-]+%.githubusercontent%.com$") ~= nil
end

local function defaultJsonDecode(text)
	local ok, rapidjson = pcall(require, "rapidjson")
	return ok and rapidjson and rapidjson.decode(text) or require("lib.json").decode(text)
end

local function defaultSha256(data)
	return require("ffi/sha2").sha256(data)
end

local function defaultArchiver()
	local ok, archiver = pcall(require, "ffi/archiver")
	return ok and type(archiver) == "table" and archiver.Reader and archiver or nil
end

local function defaultFreeSpace(path)
	local ok, util = pcall(require, "ffi/util")
	if not ok or not util.df then return nil end
	local ok_df, _, free = pcall(util.df, path)
	return ok_df and free or nil
end

local function defaultKoreaderSupports(min_version)
	local ok, Version = pcall(require, "version")
	local wanted = ok and Version:getNormalizedVersion(min_version)
	local running = ok and Version:getNormalizedCurrentVersion()
	return not wanted or not running or running >= wanted
end

function OtaUpdater.new(deps)
	deps = deps or {}
	local plugin_dir = type(deps.plugin_dir) == "string" and deps.plugin_dir:gsub("/+$", "") or ""
	local cache_dir = type(deps.cache_dir) == "string" and deps.cache_dir:gsub("/+$", "") or ""
	if plugin_dir:sub(1, 1) ~= "/" or not plugin_dir:match("[^/]%.koplugin$")
		or plugin_dir:match("/%.%.?/") or cache_dir:sub(1, 1) ~= "/" then
		return nil, E.BAD_INSTALL_PATH
	end
	return setmetatable({
		plugin_dir = plugin_dir, staging_dir = plugin_dir .. ".new", backup_dir = plugin_dir .. ".bak",
		download_path = cache_dir .. "/" .. OtaUpdater.ASSET_NAME,
		current_version = deps.current_version or require("opds_sync_version").VERSION,
		archiver = deps.archiver, sha256 = deps.sha256 or defaultSha256,
		json_decode = deps.json_decode or defaultJsonDecode, free_space = deps.free_space or defaultFreeSpace,
		koreader_supports = deps.koreader_supports or defaultKoreaderSupports,
		rename = deps.rename or os.rename, ca_file = deps.ca_file or OtaUpdater.CA_FILE,
		total_timeout = deps.total_timeout,
	}, { __index = OtaUpdater })
end

-- Deletion is limited to the staging folder, the backup folder and the downloaded zip.
function OtaUpdater:removeOwned(path)
	if path ~= self.staging_dir and path ~= self.backup_dir and path ~= self.download_path then
		error("OPDS Sync OTA: refusing to remove a path it does not own: " .. tostring(path))
	end
	return FileUtils.removeTree(path)
end

local function exists(path)
	return lfs.symlinkattributes(path, "mode") ~= nil
end

function OtaUpdater:isDevInstall()
	return lfs.symlinkattributes(self.plugin_dir, "mode") == "link"
		or lfs.attributes(self.plugin_dir .. "/.git", "mode") ~= nil
end

function OtaUpdater:hasBackup()
	local mode = lfs.symlinkattributes(self.backup_dir, "mode")
	return (mode == "link" or mode == "directory")
		and lfs.attributes(self.backup_dir .. "/_meta.lua", "mode") == "file"
end

function OtaUpdater:cleanup()
	for _, path in ipairs({ self.staging_dir, self.download_path }) do
		local ok, err = self:removeOwned(path)
		if not ok then logger.warn("OPDS Sync OTA:", "could not remove leftover", path, err) end
	end
end

local function classifyNetworkError(err)
	local text = tostring(err):lower()
	if text:find("certificate", 1, true) or text:find("ssl", 1, true) or text:find("tls", 1, true) then
		return E.TLS
	end
	return E.NETWORK
end

function OtaUpdater:request(url, extra, options)
	if lfs.attributes(self.ca_file, "mode") ~= "file" then
		return nil, E.TLS, "no CA bundle at " .. tostring(self.ca_file)
	end
	local request = Tls.options(self.ca_file)
	request.url = url
	request.method = "GET"
	request.headers = { ["User-Agent"] = "OPDSSync/" .. tostring(self.current_version) }
	for name, value in pairs(extra or {}) do request.headers[name] = value end
	options = options or {}
	options.https_only = true
	options.allow_host = OtaUpdater.isAllowedHost
	options.custom_headers = false
	options.max_redirects = OtaUpdater.MAX_REDIRECTS
	local ok, code, headers, _, info = Http.request(request, options)
	if ok then return code, headers or {}, info end
	local errors = Http.Errors or {}
	if code == (errors.TOO_LARGE or "TOO_LARGE") then return nil, E.TOO_LARGE, url end
	if errors[code] then return nil, E.NETWORK, code end
	return nil, classifyNetworkError(code), tostring(code)
end

local function findAsset(assets, name)
	for _, asset in ipairs(type(assets) == "table" and assets or {}) do
		if type(asset) == "table" and asset.name == name then return asset end
	end
end

function OtaUpdater.parseRelease(release)
	if type(release) ~= "table" or type(release.tag_name) ~= "string"
		or release.draft == true or release.prerelease == true then
		return nil, E.BAD_RESPONSE
	end
	local version = Semver.normalize(release.tag_name)
	if not version then return nil, E.BAD_RESPONSE end
	local function text(value, fallback)
		return type(value) == "string" and value or fallback
	end
	local parsed = {
		version = version, tag = release.tag_name,
		name = text(release.name, release.tag_name), notes = text(release.body, ""),
		html_url = text(release.html_url, OtaUpdater.RELEASES_URL),
	}
	local asset = findAsset(release.assets, OtaUpdater.ASSET_NAME)
	if not asset or type(asset.browser_download_url) ~= "string" then return parsed, E.NO_ASSET end
	parsed.asset_url, parsed.asset_size = asset.browser_download_url, tonumber(asset.size)
	local hex = type(asset.digest) == "string"
		and (asset.digest:match("^sha256:(%x+)$") or asset.digest:match("^(%x+)$"))
	if hex and #hex == 64 then parsed.digest = hex:lower() end
	local sidecar = findAsset(release.assets, OtaUpdater.SIDECAR_NAME)
	if sidecar then parsed.sidecar_url = text(sidecar.browser_download_url) end
	if not parsed.digest and not parsed.sidecar_url then return parsed, E.NO_DIGEST end
	if parsed.asset_size and parsed.asset_size > OtaUpdater.MAX_ASSET_SIZE then return parsed, E.TOO_LARGE end
	return parsed
end

function OtaUpdater:check(state)
	state = state or {}
	local headers = {
		["Accept"] = "application/vnd.github+json", ["X-GitHub-Api-Version"] = "2022-11-28",
	}
	if type(state.etag) == "string" and state.etag ~= "" then headers["If-None-Match"] = state.etag end
	local code, response, info = self:request(OtaUpdater.LATEST_URL, headers, {
		max_bytes = OtaUpdater.MAX_API_BYTES, total_timeout = self.total_timeout,
	})
	if not code then
		logger.warn("OPDS Sync OTA:", "check failed", response, info)
		return nil, response, info
	end
	if code == 304 then return { status = "not_modified", etag = state.etag } end
	if (code == 403 or code == 429)
		and (response["x-ratelimit-remaining"] == "0" or response["retry-after"]) then
		return nil, E.RATE_LIMITED, tonumber(response["x-ratelimit-reset"]) or true
	end
	if code ~= 200 then return nil, E.HTTP_ERROR, code end
	local ok, decoded = pcall(self.json_decode, info.body or "")
	if not ok or type(decoded) ~= "table" then return nil, E.BAD_RESPONSE end
	local release, err = OtaUpdater.parseRelease(decoded)
	if not release then return nil, err end
	local etag = type(response.etag) == "string" and response.etag or nil
	local order = Semver.compare(release.version, self.current_version)
	if order == nil or order <= 0 then return { status = "up_to_date", release = release, etag = etag } end
	if err then return nil, err, release end
	if state.skipped_version and Semver.compare(release.version, state.skipped_version) == 0 then
		return { status = "skipped", release = release, etag = etag }
	end
	logger.info("OPDS Sync OTA:", "update available", release.version)
	return { status = "update", release = release, etag = etag }
end

local function mkdirs(base, rel)
	local current = base
	for component in rel:gmatch("[^/]+") do
		current = current .. "/" .. component
		local mode = lfs.symlinkattributes(current, "mode")
		if mode ~= "directory" and (mode ~= nil or not lfs.mkdir(current)) then return nil end
	end
	return true
end

local function luaFiles(dir, prefix, found)
	for name in lfs.dir(dir) do
		if name ~= "." and name ~= ".." then
			local mode = lfs.symlinkattributes(dir .. "/" .. name, "mode")
			if mode == "directory" then
				luaFiles(dir .. "/" .. name, prefix .. name .. "/", found)
			elseif mode == "file" and name:match("%.lua$") then
				found[#found + 1] = prefix .. name
			end
		end
	end
	return found
end

function OtaUpdater:extract(release)
	local reader = self.archiver.Reader:new()
	if not reader:open(self.download_path) then return nil, E.INVALID_ARCHIVE, reader.err end
	local entries = {}
	for entry in reader:iterate() do
		entries[#entries + 1] = { path = entry.path, mode = entry.mode, size = entry.size }
	end
	reader:close()
	local checked, invalid = Archive.validate(entries, OtaUpdater.ARCHIVE_PREFIX)
	if not checked then return nil, E.INVALID_ARCHIVE, invalid end
	reader = self.archiver.Reader:new()
	if not reader:open(self.download_path) then return nil, E.INVALID_ARCHIVE, reader.err end
	local by_path = {}
	for _, entry in ipairs(checked) do by_path[entry.path] = entry end
	local function stop(err, reason)
		reader:close()
		return nil, err, reason
	end
	for entry in reader:iterate() do
		local known = by_path[entry.path]
		if not known or known.mode ~= entry.mode then
			return stop(E.INVALID_ARCHIVE, "archive changed while reading it")
		end
		local dir = known.mode == "directory" and known.rel or known.rel:match("^(.*)/[^/]*$")
		if dir and not mkdirs(self.staging_dir, dir) then return stop(E.READ_ONLY, dir) end
		if known.mode ~= "directory"
			and not reader:extractToPath(entry.path, self.staging_dir .. "/" .. known.rel) then
			return stop(E.INVALID_ARCHIVE, reader.err or known.rel)
		end
	end
	reader:close()
	for _, name in ipairs(OtaUpdater.REQUIRED_FILES) do
		if lfs.symlinkattributes(self.staging_dir .. "/" .. name, "mode") ~= "file" then
			return nil, E.VALIDATION_FAILED, "missing " .. name
		end
	end
	local version_chunk
	for _, name in ipairs(luaFiles(self.staging_dir, "", {})) do
		local chunk, err = loadfile(self.staging_dir .. "/" .. name)
		if not chunk then return nil, E.VALIDATION_FAILED, err end
		if name == "opds_sync_version.lua" then version_chunk = chunk end
	end
	setfenv(version_chunk, {})
	local ok, staged = pcall(version_chunk)
	if not ok or type(staged) ~= "table"
		or Semver.compare(staged.VERSION, release.version) ~= 0 then
		return nil, E.VALIDATION_FAILED, "version does not match " .. release.version
	end
	if type(staged.MIN_KOREADER) == "string" and not self.koreader_supports(staged.MIN_KOREADER) then
		return nil, E.KOREADER_TOO_OLD, staged.MIN_KOREADER
	end
	return true
end

function OtaUpdater:exchange(aside, incoming, warn_message)
	if exists(aside) then
		local removed, remove_err = self:removeOwned(aside)
		if not removed then return nil, E.SWAP_FAILED, remove_err end
	end
	local moved, err = self.rename(self.plugin_dir, aside)
	if not moved then return nil, E.SWAP_FAILED, err end
	local placed, place_err = self.rename(incoming, self.plugin_dir)
	if not placed then
		local restored, restore_err = self.rename(aside, self.plugin_dir)
		if not restored and warn_message then
			logger.warn("OPDS Sync OTA:", warn_message, aside, "to", self.plugin_dir, restore_err)
		end
		return nil, E.SWAP_FAILED, place_err
	end
	return true
end

function OtaUpdater:preflight(release, options)
	options = options or {}
	if not exists(self.plugin_dir) then return nil, E.BAD_INSTALL_PATH end
	if self:isDevInstall() and not options.allow_dev then return nil, E.DEV_INSTALL end
	self.archiver = self.archiver or defaultArchiver()
	if not self.archiver then return nil, E.ARCHIVE_UNSUPPORTED end
	local free = self.free_space(self.plugin_dir:match("^(.*)/[^/]*$") or "/")
	local needed = (release.asset_size or OtaUpdater.MAX_ASSET_SIZE) * OtaUpdater.SPACE_FACTOR
	if free and free < needed then return nil, E.LOW_SPACE, needed end
	-- Creating the staging folder also checks that the plugins folder is writable.
	if exists(self.staging_dir) then
		local removed, err = self:removeOwned(self.staging_dir)
		if not removed then return nil, E.READ_ONLY, err end
	end
	if not lfs.mkdir(self.staging_dir) then return nil, E.READ_ONLY, self.staging_dir end
	return true
end

function OtaUpdater:fetch(release, progress)
	local digest = release.digest
	if not digest and release.sidecar_url then
		local code, _, info = self:request(release.sidecar_url, { ["Accept"] = "application/octet-stream" }, {
			max_bytes = 4096,
		})
		local hex = code == 200 and (info.body or ""):match("^%s*(%x+)") or nil
		if hex and #hex == 64 then digest = hex:lower() end
	end
	if not digest then return nil, E.NO_DIGEST end
	local file, written
	local function sink()
		if file then file:close() end
		file = io.open(self.download_path, "wb")
		written = 0
		if not file then return nil, E.READ_ONLY end
		return function(chunk)
			if chunk == nil then return 1 end
			written = written + #chunk
			if written > OtaUpdater.MAX_ASSET_SIZE then return nil, E.TOO_LARGE end
			if progress and progress(written, release.asset_size) == false then return nil, "cancelled" end
			return file:write(chunk) and 1 or nil
		end
	end
	local code, err, detail = self:request(release.asset_url, { ["Accept"] = "application/octet-stream" }, {
		sink = sink,
	})
	if file then file:close() end
	if not code then return nil, err, detail end
	if code ~= 200 then return nil, E.HTTP_ERROR, code end
	return digest, written
end

function OtaUpdater:apply(release, digest, size)
	local function staged()
		if release.asset_size and size ~= release.asset_size then return nil, E.DIGEST_MISMATCH, "size" end
		local file = io.open(self.download_path, "rb")
		local data = file and file:read("*a")
		if file then file:close() end
		if not data or self.sha256(data):lower() ~= digest then return nil, E.DIGEST_MISMATCH end
		data = nil -- luacheck: ignore 311
		local ok, err, detail = self:extract(release)
		if ok then
			ok, err, detail = self:exchange(
				self.backup_dir, self.staging_dir, "could not put the plugin back; rename"
			)
		end
		if not ok then return nil, err, detail end
		return true
	end
	local ok, err, detail = staged()
	self:cleanup()
	if not ok then
		logger.warn("OPDS Sync OTA:", "install failed", err, detail)
		return nil, err, detail
	end
	OtaUpdater.restart_pending = true
	logger.info("OPDS Sync OTA:", "installed", release.version)
	return true
end

function OtaUpdater:install(release, options)
	options = options or {}
	local ok, err, detail = self:preflight(release, options)
	if not ok then return nil, err, detail end
	local digest, size_or_error, fetch_detail = self:fetch(release, options.progress)
	if digest then return self:apply(release, digest, size_or_error) end
	self:cleanup()
	logger.warn("OPDS Sync OTA:", "download failed", size_or_error, fetch_detail)
	return nil, size_or_error, fetch_detail
end

function OtaUpdater:rollback()
	if not self:hasBackup() then return nil, E.NO_BACKUP end
	-- plugin -> .new, .bak -> plugin, .new -> .bak
	local moved, move_err, detail = self:exchange(self.staging_dir, self.backup_dir)
	if not moved then return nil, move_err, detail end
	local kept, keep_err = self.rename(self.staging_dir, self.backup_dir)
	if not kept then
		logger.warn("OPDS Sync OTA:", "rolled back, but could not keep the newer version as the backup", keep_err)
	end
	OtaUpdater.restart_pending = true
	logger.info("OPDS Sync OTA:", "rolled back")
	return true
end

return OtaUpdater
