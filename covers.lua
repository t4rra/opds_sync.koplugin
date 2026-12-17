-- Cover disk cache, decoded-cover memory budget and asynchronous image loading.
local DataStorage = require("datastorage")
local lfs = require("libs/libkoreader-lfs")
local bit = require("bit")
local logger = require("logger")
local util = require("util")
local Covers = {}
local IMAGE_TIMEOUT, IMAGE_MAX_TIME = 10, 30
local MAX_PARALLEL = 2
local POLL_INTERVAL = 0.05
local INPUT_QUIET_TIME = 0.25
local BATCH_DELAY = 0.2
local DEFAULT_CACHE_MB = 64
local DEFAULT_TTL_MINUTES = 720
local DECODED_MAX_BYTES = 8 * 1024 * 1024

-- Disk cache: one hashed file per cache key under <data dir>/cache/opds_sync/covers.
local CACHE_DIR = ((DataStorage.getFullDataDir and DataStorage:getFullDataDir()) or DataStorage:getDataDir())
	.. "/cache/opds_sync/covers"
local Cache = {}
Covers.Cache = Cache

local function cachePath(url)
	local h1, h2 = 5381, 2166136261
	for i = 1, #url do
		local b = url:byte(i)
		h1 = bit.tobit(bit.bxor(h1 * 33, b))
		-- Both products stay exact as doubles on every interpreter or JIT trace.
		h2 = bit.tobit(h2 * 403 + bit.lshift(h2, 24) + b)
	end
	return CACHE_DIR .. "/" .. bit.tohex(h1) .. bit.tohex(h2) .. ".img"
end

local function pruneToMaxBytes(max_bytes)
	if not max_bytes or max_bytes <= 0 or lfs.attributes(CACHE_DIR, "mode") ~= "directory" then return end
	local files, total = {}, 0
	for name in lfs.dir(CACHE_DIR) do
		local attr = name:sub(-4) == ".img" and lfs.attributes(CACHE_DIR .. "/" .. name)
		if attr and attr.mode == "file" then
			local size = attr.size or 0
			files[#files + 1] = { name = name, size = size, mtime = attr.modification or 0 }
			total = total + size
		end
	end
	table.sort(files, function(a, b) return a.mtime < b.mtime end)
	for _, file in ipairs(files) do
		if total <= max_bytes then return end
		os.remove(CACHE_DIR .. "/" .. file.name)
		total = total - file.size
	end
end

function Cache.get(url, ttl_seconds)
	local path = cachePath(url)
	local attr = lfs.attributes(path)
	local file = attr and attr.mode == "file" and io.open(path, "rb")
	if not file then return nil end
	local content = file:read("*a")
	file:close()
	if not content or content == "" then return nil end
	local age = os.time() - (attr.modification or 0)
	return { content = content, stale = ttl_seconds and age > ttl_seconds or false, age_seconds = age }
end

function Cache.put(url, content, max_bytes)
	if not content or content == "" or not util.makePath(CACHE_DIR) then return false end
	-- Write beside the target and rename so a crash never leaves a truncated cover.
	local path = cachePath(url)
	local tmp = path .. ".tmp"
	local file = io.open(tmp, "wb")
	if not file then return false end
	local written, closed = file:write(content), file:close()
	local ok = written and closed and os.rename(tmp, path)
	if not ok then os.remove(tmp) end
	if ok and max_bytes and max_bytes > 0 then pruneToMaxBytes(max_bytes) end
	return ok and true or false
end

function Cache.clear()
	if lfs.attributes(CACHE_DIR, "mode") ~= "directory" then return end
	for name in lfs.dir(CACHE_DIR) do if name:sub(-4) == ".img" or name:sub(-4) == ".tmp" then os.remove(CACHE_DIR .. "/" .. name) end end
end

function Cache.purge()
	Cache.clear()
	lfs.rmdir(CACHE_DIR)
	lfs.rmdir(CACHE_DIR:match("^(.*)/[^/]+$"))
end

-- Decoded cover memory: entries are evicted LRU unless pinned.
local Memory = {}
Memory.__index = Memory
Covers.Memory = Memory

local function detach(memory, record)
	local entry = record.entry
	if not entry then return end
	memory.entries[entry] = nil
	entry.cover_bb, entry.lazy_load_cover, record.entry = nil, true, nil
end

local function freeRecord(memory, record)
	assert(record.pins == 0, "cannot free a pinned cover")
	detach(memory, record)
	memory.records[record.bb] = nil
	memory.bytes = memory.bytes - record.bytes
	record.bb:free()
end

local function retire(memory, record)
	record.retired = true
	if record.pins == 0 then freeRecord(memory, record) else detach(memory, record) end
end

local function trim(memory)
	while memory.bytes > memory.max_bytes do
		local oldest
		for _, record in pairs(memory.records) do
			if record.pins == 0 and (not oldest or record.used < oldest.used) then oldest = record end
		end
		if not oldest then return end
		freeRecord(memory, oldest)
	end
end

function Memory:new(max_bytes) return setmetatable({ max_bytes = max_bytes or DECODED_MAX_BYTES, bytes = 0, clock = 0, records = {}, entries = {} }, self) end

function Memory:pin(bb)
	local record = assert(self.records[bb], "cannot pin an unowned cover")
	self.clock, record.used, record.pins = self.clock + 1, self.clock + 1, record.pins + 1
	local released = false
	return function()
		if released then return end
		released = true
		record.pins = record.pins - 1
		if record.pins == 0 and record.retired then freeRecord(self, record) end
		trim(self)
	end
end

function Memory:add(entry, bb)
	assert(not self.records[bb], "cover is already owned")
	if entry and self.entries[entry] then retire(self, self.entries[entry]) end
	-- Count the padded allocation BlitBuffer actually made, including row padding.
	local bytes = assert(tonumber(bb.stride * bb.h), "cover has no allocation size")
	local record = { bb = bb, bytes = bytes, pins = 0, entry = entry, retired = entry == nil }
	self.records[bb], self.bytes = record, self.bytes + bytes
	if entry then self.entries[entry], entry.cover_bb, entry.lazy_load_cover = record, bb, false end
	local release = self:pin(bb)
	trim(self)
	return release
end

function Memory:get(entry)
	local record = self.entries[entry]
	if not record then return nil end
	self.clock, record.used = self.clock + 1, self.clock + 1
	return record.bb
end

function Memory:clear() for _, record in pairs(self.records) do retire(self, record) end end

-- Image loading: forks fetch to temporary files; decoding and cache writes stay in-process.
local active_jobs = 0
local time, UIManager, FFIUtil, ffi, Http
local function loadImageDeps()
	if time then return end
	time, UIManager, FFIUtil, ffi, Http = require("ui/time"), require("ui/uimanager"), require("ffi/util"), require("ffi"), require("net.http")
	require("ffi/posix_h")
	-- A no-op when KOReader already declared prctl; Linux children die with their parent.
	if ffi.os == "Linux" then pcall(ffi.cdef, "int prctl(int, ...);") end
end

local Batch = {}
Batch.__index = Batch

function Batch:defer(seconds) self.pause_until = math.max(self.pause_until or 0, time.now() + time.s(seconds or INPUT_QUIET_TIME)) end

local function startFetch(url, username, password, basic_auth_origin)
	-- A pipe could fill and block the child, so the body goes through a temporary file.
	local has_path, path = pcall(os.tmpname)
	if not has_path or not path then return nil end
	local parent = ffi.C.getpid()
	local pid = FFIUtil.runInSubProcess(function()
		if ffi.os == "Linux" then
			-- Die with the UI process (PR_SET_PDEATHSIG = 1, SIGKILL = 9).
			local word = ffi.typeof("unsigned long")
			if ffi.C.prctl(1, word(9), word(0), word(0), word(0)) ~= 0 or ffi.C.getppid() ~= parent then return end
		end
		local success, content = Http.fetch(url, IMAGE_TIMEOUT, IMAGE_MAX_TIME, username, password, basic_auth_origin)
		if success and content and content ~= "" then
			local file = io.open(path, "wb")
			if file then
				file:write(content)
				file:close()
			end
		end
	end)
	if not pid then
		os.remove(path)
		return nil
	end
	active_jobs = active_jobs + 1
	return { pid = pid, path = path, url = url, deadline = time.now() + time.s(IMAGE_MAX_TIME + 5) }
end

local function releaseSlot(job)
	if job.slot_released then return end
	job.slot_released = true
	active_jobs = active_jobs - 1
end

local function stopFetch(job)
	if not FFIUtil.isSubProcessDone(job.pid) then
		-- The child has no descendants, so kill its PID directly before the group is set up.
		ffi.C.kill(job.pid, 9)
		FFIUtil.isSubProcessDone(job.pid, true)
	end
	releaseSlot(job)
	os.remove(job.path)
end

local function readFetch(job)
	local file = io.open(job.path, "rb")
	local content = file and file:read("*a")
	if file then file:close() end
	os.remove(job.path)
	return content ~= "" and content or nil
end

local function startBatch(batch, urls, callback)
	loadImageDeps()
	setmetatable(batch, Batch)
	batch.callback, batch.loading, batch.cancelled = callback, #urls > 0, false
	local stop_loading, delivered, blocked = false, false, false
	local next_index, jobs, ready = 1, {}, {}
	local continuation, pending_fetch, delay
	local ttl_seconds = (batch.cache_ttl_minutes or DEFAULT_TTL_MINUTES) * 60
	local max_bytes = (batch.cache_max_mb or DEFAULT_CACHE_MB) * 1024 * 1024
	local function deliver(url, content, cache_key, stale_content)
		if content and cache_key and not Cache.put(cache_key, content, max_bytes) then
			logger.warn("OPDS Sync", "ImageLoader:", "Failed to cache cover")
		elseif not content then
			logger.warn("OPDS Sync", "ImageLoader:", "Failed to download cover:", url)
			content = stale_content
		end
		if stop_loading or not content then return end
		delivered = true
		if not batch.callback then return end
		local more = batch.callback(url, content)
		if not stop_loading and type(more) == "function" then continuation = more end
	end
	local poll, after_paint, paint_wrapper, halt
	after_paint = function()
		paint_wrapper = nil
		if not stop_loading then UIManager:scheduleIn(delay, poll) end
	end
	halt = function()
		stop_loading, batch.loading, batch.cancelled = true, false, true
		batch.callback, continuation, pending_fetch = nil, nil, nil
		UIManager:unschedule(poll)
		UIManager:unschedule(after_paint)
		if paint_wrapper then UIManager:unschedule(paint_wrapper) end
		for _, job in ipairs(jobs) do stopFetch(job) end
		jobs = {}
		for _, job in ipairs(ready) do
			if not job.failed then os.remove(job.path) end
		end
		ready = {}
	end
	poll = function()
		if stop_loading then return end
		if batch.can_continue and not batch.can_continue() then
			halt()
			return
		end
		delivered, blocked = false, false
		-- Reap finished children even during input; disk reads and callbacks wait for an idle slice.
		for index = #jobs, 1, -1 do
			local job = jobs[index]
			local done = FFIUtil.isSubProcessDone(job.pid)
			if done or time.now() > job.deadline then
				table.remove(jobs, index)
				if done then
					releaseSlot(job)
				else
					stopFetch(job)
					job.failed = true
				end
				ready[#ready + 1] = job
			end
		end
		if time.now() < (batch.pause_until or 0) then
			-- Input postpones expensive work; it never kills or restarts a download.
			UIManager:scheduleIn(POLL_INTERVAL, poll)
			return
		end
		-- One shared work slot: a continuation, a completed fetch, or a cache lookup/new fetch.
		if continuation then
			local work = continuation
			continuation, delivered = nil, true
			local more = work()
			if not stop_loading and type(more) == "function" then continuation = more end
		elseif #ready > 0 then
			local job = table.remove(ready, 1)
			deliver(job.url, not job.failed and readFetch(job) or nil, job.cache_key, job.stale_content)
		elseif #jobs + #ready < MAX_PARALLEL and (pending_fetch or next_index <= #urls) then
			if not pending_fetch then
				pending_fetch = { url = urls[next_index] }
				next_index = next_index + 1
			end
			local fetch = pending_fetch
			local cache_key = batch.cover_cache_enabled ~= false
				and Http.cacheKey(fetch.url, batch.username, batch.password, batch.basic_auth_origin)
			-- Headers or credentials may change while waiting for another batch's worker slot.
			if fetch.cache_key ~= cache_key then
				fetch.cache_key = cache_key
				local cached = cache_key and Cache.get(cache_key, ttl_seconds)
				fetch.stale_content = cached and cached.content or nil
				if cached and not cached.stale then
					pending_fetch = nil
					deliver(fetch.url, cached.content)
				end
			end
			-- Contention is not a fork failure: wait rather than fetching synchronously.
			if pending_fetch and active_jobs < MAX_PARALLEL then
				pending_fetch = nil
				local job = batch.parallel_downloads ~= false
					and startFetch(fetch.url, batch.username, batch.password, batch.basic_auth_origin)
				if job then
					job.stale_content, job.cache_key = fetch.stale_content, fetch.cache_key
					jobs[#jobs + 1] = job
				elseif batch.prefetch then
					logger.warn("OPDS Sync", "ImageLoader:", "Skipping cover prefetch: subprocess unavailable")
					next_index = #urls + 1
				else
					local success, content = Http.fetch(fetch.url, IMAGE_TIMEOUT, IMAGE_MAX_TIME,
						batch.username, batch.password, batch.basic_auth_origin)
					deliver(fetch.url, success and content or nil, fetch.cache_key, fetch.stale_content)
					-- The fetch blocked the UI: end this tick so it can run before the next cover.
					blocked = true
				end
			end
		end
		if stop_loading then return end
		batch.loading = #jobs > 0 or #ready > 0 or continuation ~= nil
			or pending_fetch ~= nil or next_index <= #urls
		if batch.loading then
			delay = blocked and BATCH_DELAY or POLL_INTERVAL
			if delivered then
				-- Start the positive delay after repaint, not before a slow e-ink paint.
				paint_wrapper = UIManager:tickAfterNext(after_paint)
			else
				UIManager:scheduleIn(delay, poll)
			end
		end
	end
	if batch.loading then UIManager:nextTick(poll) end
	return batch, halt
end

function Covers.loadImages(urls, callback, username, password, cache_enabled, max_mb, ttl_minutes, parallel_downloads, basic_auth_origin)
	return startBatch({ username = username, password = password, basic_auth_origin = basic_auth_origin,
		cover_cache_enabled = cache_enabled ~= false, cache_max_mb = max_mb, cache_ttl_minutes = ttl_minutes,
		parallel_downloads = parallel_downloads ~= false }, urls, callback)
end

function Covers.prefetch(urls, username, password, max_mb, ttl_minutes, can_continue, basic_auth_origin)
	return startBatch({ prefetch = true, username = username, password = password, basic_auth_origin = basic_auth_origin,
		cover_cache_enabled = true, parallel_downloads = true, cache_max_mb = max_mb,
		cache_ttl_minutes = ttl_minutes, can_continue = can_continue }, urls, nil)
end

function Covers.clearCache() Cache.clear() end
function Covers.purgeCache() Cache.purge() end

return Covers
