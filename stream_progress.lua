-- Local resume positions and the acknowledged synchronization baseline of a streamed book.
local logger = require("logger")
local pageNumber = require("feed.entry").pageNumber
local Progress = { MAX_SAVED_STREAMS = 500 }
Progress.__index = Progress

local function snapshot(remote) return { position = remote.position, page = remote.page, completed = remote.completed, modified = remote.modified } end

local function validBaseline(baseline, count)
	if type(baseline) ~= "table" or type(baseline.remote) ~= "table" then return false end
	local remote = baseline.remote
	local position = remote.position
	if type(position) ~= "number" or position < 0 or position % 1 ~= 0 or (count and position > count) then return false end
	if not pageNumber(remote.page) or (count and remote.page > count) then return false end
	if type(remote.completed) ~= "boolean" then return false end
	if remote.modified ~= nil and type(remote.modified) ~= "string" then return false end
	local local_page = baseline.local_page
	return local_page == nil or (type(local_page) == "number" and pageNumber(local_page) ~= nil)
end

function Progress.new(settings, key, count, save, scope)
	local records = settings.stream_progress or {}
	local record = records[key]
	if record ~= nil and (type(record) ~= "table" or not pageNumber(record.page)) then
		logger.warn("OPDSPSE: invalid saved stream position")
		record = nil
	end
	local self = setmetatable({
		settings = settings, key = key, count = pageNumber(count), save = save, scope = scope, records = records,
		record = record or {},
	}, Progress)
	local sync = self.record.sync
	if sync and (not validBaseline(sync, self.count) or (scope and sync.scope ~= scope)) then
		logger.warn("OPDSPSE: discarding invalid saved stream synchronization baseline")
		sync = nil
	end
	self.record.sync = sync
	return self
end

function Progress:page() return pageNumber(self.record.page) end

function Progress:pending()
	local page = self:page()
	return page ~= nil and (not self.record.sync or page ~= self.record.sync.local_page)
end

function Progress:resolve(remote, provider)
	local page, baseline = self:page(), self.record.sync
	if not page then return "remote" end
	local target, completed = provider:target(page)
	if remote.position == target and remote.completed == completed then return "equal" end
	if baseline and provider.same(baseline.remote, remote) then return "local" end
	if baseline and not self:pending() then return "remote" end
	return "conflict"
end

-- A chosen remote position is adopted only after its image is painted; a failed load keeps local progress.
function Progress:cancelChoice() self.adopting, self.keeping = nil, nil end

function Progress:adopt(remote) self.adopting, self.keeping = snapshot(remote), nil end

function Progress:keepLocal(remote, page)
	self.adopting = nil
	if page then
		self.keeping = { remote = snapshot(remote), page = page }
		return
	end
	self.record.sync, self.dirty = { remote = snapshot(remote), scope = self.scope }, true
end

function Progress:acknowledge(remote, sent_page)
	self.record.sync, self.dirty = { remote = snapshot(remote), local_page = sent_page, scope = self.scope }, true
end

function Progress:recordPage(page)
	page = pageNumber(page)
	if not page or (self.count and page > self.count) then return false end
	self.record.page, self.record.updated = page, os.time()
	if self.adopting and self.adopting.page == page then
		self:acknowledge(self.adopting, page)
	elseif self.keeping and self.keeping.page == page then
		self:keepLocal(self.keeping.remote)
	end
	self.adopting, self.keeping = nil, nil
	self.records[self.key], self.settings.stream_progress, self.dirty = self.record, self.records, true
	local others = {}
	for record_key, other in pairs(self.records) do
		if record_key ~= self.key then
			others[#others + 1] = { key = record_key, updated = type(other) == "table" and tonumber(other.updated) or 0 }
		end
	end
	table.sort(others, function(left, right) return left.updated < right.updated end)
	for index = 1, #others - self.MAX_SAVED_STREAMS + 1 do self.records[others[index].key] = nil end
	return true
end

function Progress:flush()
	if not self.dirty then return end
	self.save(self.records)
	self.dirty = false
end
return Progress
