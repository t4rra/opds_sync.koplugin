-- Page-stream reader, local progress, and two-way progress synchronization with Kavita/Komga.
local ButtonDialog = require("ui/widget/buttondialog")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local ImageViewer = require("ui/widget/imageviewer")
local RenderImage = require("ui/renderimage")
local Screen = require("device").screen
local TrapWidget = require("ui/widget/trapwidget")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local socketutil = require("socketutil")
local Http = require("net.http")
local socketurl = require("socket.url")
local logger = require("logger")
local Catalog = require("catalog")
local Entry = require("feed.entry")
local Progress = require("stream_progress")
local Provider = require("stream_provider")
local sha2 = require("ffi/sha2")
local T = require("ffi/util").template
local _ = require("gettext")
local Stream = {}
local active_viewer, active_sync
local TIMEOUT = 60

local function info(text) UIManager:show(InfoMessage:new { text = text }) end

local function reject(message, detail)
	logger.warn("OPDSPSE:", detail or message)
	info(message)
end

local function loadInWorker(request, callback, options)
	local background = options and options.background == true
	local widget = background and {} or TrapWidget:new { text = options and options.text or _("Loading page... (tap or press a key to cancel)") }
	local job = {}
	function job:cancel(reason)
		if self.done or self.cancelled then return true end
		self.cancelled = reason or "cancelled"
		if widget.dismiss_callback then widget.dismiss_callback() end
		return true
	end
	function widget:handleEvent(event)
		if event.handler == "onKeyPress" or event.handler == "onKeyRepeat" or event.handler == "onGesture" then return job:cancel() end
		return TrapWidget.handleEvent(self, event)
	end
	function widget:onSuspend() return job:cancel() end
	function widget:onCloseWidget()
		if job.widget_closed then return end
		job.widget_closed = true
		job:cancel()
		return TrapWidget.onCloseWidget(self)
	end
	Trapper:wrap(function()
		if not background then
			UIManager:show(widget)
			UIManager:forceRePaint()
		end
		local function timeout() job:cancel("timeout") end
		UIManager:scheduleIn(TIMEOUT, timeout)
		local completed, packet = Trapper:dismissableRunInSubprocess(function()
			local ok, result = pcall(request)
			socketutil:reset_timeout()
			return ok and result or nil
		end, widget)
		job.done = true
		UIManager:unschedule(timeout)
		if not background and not job.widget_closed then UIManager:close(widget) end
		local reason = job.cancelled or (not completed and "unavailable" or type(packet) ~= "table" and "failed")
		if reason then return callback(nil, reason) end
		callback(packet)
	end)
	return job
end

local Sync = {}
Sync.__index = Sync

function Sync.new(progress, provider, allowed)
	local self = setmetatable({ progress = progress, provider = provider, allowed = allowed, generation = 0 }, Sync)
	self.send = function() self:push() end
	return self
end

function Sync:cancel()
	self.generation = self.generation + 1
	UIManager:unschedule(self.send)
	if self.job then
		self.job:cancel()
		self.job = nil
	end
	if self.dialog then
		UIManager:close(self.dialog)
		self.dialog = nil
	end
end

function Sync:pause()
	self.paused, self.ready = true, false
	self:cancel()
	self.progress:cancelChoice()
	self.progress:flush()
end

function Sync:stop()
	self.stopped = true
	self:pause()
end

function Sync:failure(message)
	self:pause()
	logger.warn("OPDS Sync stream synchronization paused")
	info((message or _("Could not synchronize reading progress.")) .. "\n\n"
		.. _("Progress is saved locally. Reopen this stream to retry synchronization."))
end

function Sync:request(work, done, background)
	if self.stopped or not self.allowed() then
		return self:failure(_("Catalog settings changed. Server synchronization has stopped."))
	end
	local generation = self.generation
	local job = loadInWorker(function()
		local value, err = work()
		return { value = value, err = type(err) == "string" and err or nil }
	end, function(packet, reason)
		if self.stopped or generation ~= self.generation then return end
		self.job = nil
		if not self.allowed() then
			return self:failure(_("Catalog settings changed. Server synchronization has stopped."))
		end
		if packet and packet.value ~= nil then return done(packet.value) end
		if reason == "cancelled" then self:pause() else self:failure(packet and packet.err or nil) end
		done(nil, reason)
	end, { background = background, text = _("Checking reading progress... (tap or press a key to cancel)") })
	if not job.done then self.job = job end
end

function Sync:display(page)
	self.ready = false
	if self.viewer then self.viewer:adoptStreamPage(page) else self.viewer = self.open(page) end
end

function Sync:select(remote, choice, page)
	self.remote, self.paused = remote, false
	if choice == "remote" or choice == "equal" then
		page = remote.page
		self.progress:adopt(remote)
	elseif choice == "keep" then
		self.progress:keepLocal(remote, page)
	end
	self:display(page)
end

function Sync:conflict(remote, explicit_page)
	self.paused, self.ready = true, false
	UIManager:unschedule(self.send)
	if self.viewer then
		self.viewer:cancelPageRequest()
		UIManager:forceRePaint()
	end
	local page = math.min(explicit_page or self.progress:page() or 1, self.provider.count)
	local incomplete, complete = _("in progress"), _("complete")
	local function choose(choice)
		local dialog = self.dialog
		self.dialog = nil
		UIManager:close(dialog)
		if self.stopped then return end
		if choice == "offline" then
			self.paused = true
			self:display(page)
		else
			self:select(remote, choice, page)
		end
	end
	local function choice_row(text, choice)
		return { { text = text, callback = function() choose(choice) end } }
	end
	self.dialog = ButtonDialog:new {
		title = T(
			_("Reading progress differs.\n\nDevice: page %1 (%2)\nServer: page %3 (%4)\n\nChoose a position. Rewinds are allowed; the highest page is not chosen automatically."),
			page, page == self.provider.count and complete or incomplete, remote.page, remote.completed and complete or incomplete
		),
		dismissable = false,
		buttons = {
			choice_row(T(_("Use device page %1"), page), "keep"),
			choice_row(T(_("Use server page %1"), remote.page), "remote"),
			choice_row(_("Read locally without syncing"), "offline"),
		},
	}
	UIManager:show(self.dialog)
end

function Sync:start(open, fallback, explicit_page)
	self.open = open
	self:cancel()
	self.progress:cancelChoice()
	self.paused, self.ready = true, false
	self:request(function() return self.provider:pull() end, function(remote, reason)
		if not remote then
			if reason ~= "cancelled" then self:display(explicit_page or self.progress:page() or fallback or 1) end
			return
		end
		local choice = self.progress:resolve(remote, self.provider)
		if explicit_page then
			local position, completed = self.provider:target(explicit_page)
			choice = remote.position == position and remote.completed == completed and "equal" or "conflict"
		end
		if choice == "conflict" then self:conflict(remote, explicit_page) else self:select(remote, choice, self.progress:page()) end
	end, false)
end

function Sync:onPage(page)
	if self.stopped then return end
	self.progress:recordPage(page)
	self.progress:flush()
	self.ready = true
	self:schedule()
end

function Sync:schedule()
	UIManager:unschedule(self.send)
	if not self.stopped and not self.paused and self.ready and not self.job and self.progress:pending() then
		UIManager:scheduleIn(2, self.send)
	end
end

function Sync:push()
	if self.stopped or self.paused or not self.ready or self.job or not self.progress:pending() then return end
	local page, expected = self.progress:page(), self.remote
	self:request(function() return self.provider:synchronize(expected, page) end, function(result)
		if not result then return end
		if result.conflict then
			self:conflict(result.remote)
		else
			self.remote = result.remote
			self.progress:acknowledge(result.remote, page)
			self.progress:flush()
			self:schedule()
		end
	end, true)
end

local function jumpToPage(viewer, count, on_select)
	local input_dialog
	local function submit()
		local page_num = Entry.pageNumber(input_dialog:getInputText())
		if page_num and page_num <= count then
			UIManager:close(input_dialog)
			if on_select then on_select(page_num) else viewer:switchToImageNum(page_num) end
		else
			info(_("Enter a whole page number within the displayed range."))
		end
	end
	input_dialog = InputDialog:new {
		title = _("Enter page number"),
		input_type = "number",
		input_hint = string.format("(1 - %d)", count),
		buttons = { {
			{ text = _("Cancel"), id = "close", callback = function() UIManager:close(input_dialog) end },
			{ text = _("Stream"), is_enter_default = true, callback = submit },
		} },
	}
	UIManager:show(input_dialog)
	input_dialog:onShowKeyboard()
end

local function streamPages(remote_url, count, continue, username, password, last_page_read, options)
	local parsed = type(remote_url) == "string" and socketurl.parse(remote_url)
	if not parsed or not parsed.host or (parsed.scheme ~= "http" and parsed.scheme ~= "https") then
		return reject(_("Invalid stream URL."), "invalid stream URL")
	end
	count = Entry.pageNumber(count)
	if not count then return reject(_("Invalid stream page count.")) end
	if count > 1 and not remote_url:find("{pageNumber}", 1, true) then
		return reject(_("Invalid stream URL."), "missing page-number template")
	end
	local kavita, provider_error = Entry.parseKavitaStream(remote_url)
	if provider_error then return reject(_("Invalid stream URL."), provider_error) end
	if continue then
		local function choose(page) streamPages(remote_url, count, false, username, password, page, options) end
		return jumpToPage(nil, count, choose)
	end
	local initial_page = Entry.pageNumber(last_page_read)
	local lookup_progress = not initial_page and kavita ~= nil
	initial_page = math.min(initial_page or 1, count)
	if active_sync and active_sync ~= (options and options.sync_owner) then
		active_sync:stop()
		active_sync = nil
	end
	if active_viewer then UIManager:close(active_viewer) end
	local closed, loaded_page, request_generation = false, nil, 0
	local prepared_page, prepared_image = 1, RenderImage:renderImageFile("resources/koreader.png", false)
	local basic_auth_origin = options and options.basic_auth_origin
	local lookup_provider = lookup_progress and Provider.lookup(remote_url, username, password, basic_auth_origin)
	local page_table = setmetatable({ image_disposable = true }, {
		__index = function(_, key)
			if key ~= prepared_page then return nil end
			local image = prepared_image
			prepared_image = nil
			return image
		end,
	})
	local function lookupPage(provider)
		local ok, progress = pcall(function()
			local authed, token = provider:authenticate()
			if not authed then return nil end
			return provider:request("GET", "/api/Reader/get-progress?chapterId=" .. provider.chapter, 200, nil, token)
		end)
		if not ok or type(progress) ~= "table" or type(progress.pageNum) ~= "number" then return nil end
		return math.min(Entry.pageNumber(progress.pageNum + 1) or 1, count)
	end
	local function fetch(page, lookup)
		if lookup and lookup_provider then page = lookupPage(lookup_provider) or page end
		local index = string.format("%.0f", page - 1)
		local page_url = kavita and (kavita.base .. "/api/Reader/image?chapterId=" .. kavita.chapter
			.. "&page=" .. index .. "&apiKey=" .. kavita.api_key .. "&extractPdf=true")
			or remote_url:gsub("{pageNumber}", index):gsub("{maxWidth}", tostring(Screen:getWidth()))
		socketutil:set_timeout(socketutil.FILE_BLOCK_TIMEOUT, socketutil.FILE_TOTAL_TIMEOUT)
		local ok, code, headers, __, response = Http.request({
			url = page_url, headers = { ["Accept-Encoding"] = "identity" }, user = username, password = password,
		}, { basic_auth_origin = basic_auth_origin })
		socketutil:reset_timeout()
		if not ok or code ~= 200 or not headers then return nil end
		return { page = page, data = (response and response.body) or "" }
	end
	local viewer = ImageViewer:new {
		image = page_table, fullscreen = true, with_title_bar = false,
		image_disposable = false, images_list_nb = count,
	}
	active_viewer = viewer
	viewer._images_list_cur = initial_page
	if initial_page ~= 1 then viewer:update() end
	function viewer:cancelPageRequest()
		request_generation = request_generation + 1
		local job = self._page_job
		self._page_job = nil
		if job then job:cancel() end
	end
	function viewer:switchToImageNum(page, lookup)
		if closed then return end
		page = Entry.pageNumber(page)
		if not page or page > count then return end
		self:cancelPageRequest()
		if page == loaded_page and not lookup then return end
		local generation = request_generation
		local job = loadInWorker(function()
			return fetch(page, lookup)
		end, function(packet, reason)
			if closed or generation ~= request_generation then return end
			self._page_job = nil
			local result_page, ok, image = packet and Entry.pageNumber(packet.page)
			if result_page and result_page <= count and type(packet.data) == "string" then
				ok, image = pcall(RenderImage.renderImageData, RenderImage, packet.data, #packet.data, false)
			end
			if not ok or not image then
				return UIManager:nextTick(function()
					if closed or generation ~= request_generation then return end
					if not loaded_page then UIManager:close(self) end
					if reason == "cancelled" then return end
					info(reason == "unavailable"
						and _("Background page loading is unavailable. Try again or download the book instead.")
						or _("Could not load this page. Reading progress was not changed."))
				end)
			end
			prepared_page, prepared_image, loaded_page = result_page, image, result_page
			if self._images_list_cur == result_page then self._images_list_cur = 0 end
			ImageViewer.switchToImageNum(self, result_page)
		end)
		if not job.done then self._page_job = job end
	end
	local recorded_page
	function viewer:adoptStreamPage(page)
		recorded_page = nil
		self:switchToImageNum(page)
		UIManager:setDirty(self, "ui")
	end
	function viewer:paintTo(...)
		ImageViewer.paintTo(self, ...)
		if options and options.on_page and loaded_page == self._images_list_cur and recorded_page ~= loaded_page then
			recorded_page = loaded_page
			options.on_page(loaded_page)
		end
	end
	function viewer:onSuspend()
		self:cancelPageRequest()
		if options and options.on_flush then options.on_flush() end
		if not closed and not loaded_page then UIManager:close(self) end
	end
	function viewer:onResume() if not closed and options and options.on_resume then options.on_resume() end end
	function viewer:onCloseWidget()
		closed = true
		self:onSuspend()
		if options and options.on_close then options.on_close() end
		if active_viewer == self then active_viewer = nil end
		return ImageViewer.onCloseWidget(self)
	end
	UIManager:show(viewer)
	viewer:switchToImageNum(initial_page, lookup_progress)
	return viewer
end

local function openBook(browser, item, acquisition, choose_page, use_feed_position)
	if type(acquisition.href) ~= "string" then return streamPages(acquisition.href, acquisition.count, choose_page) end
	local catalog_url = browser.root_catalog_url
	local username, password = browser.root_catalog_username, browser.root_catalog_password
	local settings = browser.settings
	local provider, err = Provider.new(acquisition.href, Entry.pageNumber(acquisition.count), catalog_url, username, password)
	local origin = catalog_url or false
	if type(settings) ~= "table" then return streamPages(acquisition.href, acquisition.count, choose_page, username, password, acquisition.last_read, { basic_auth_origin = origin }) end
	if browser.root_catalog_stream_sync == true and not provider then info((err or "") .. "\n\n" .. _("This stream will use local progress only.")) end
	if settings.stream_progress ~= nil and type(settings.stream_progress) ~= "table" then settings.stream_progress = nil end
	local identity = type(item.id) == "string" and item.id ~= "" and item.id or acquisition.href
	local key = sha2.sha256(table.concat({ catalog_url or acquisition.href, username or "", identity }, "\0"))
	local cache_key = Http.cacheKey(acquisition.href, username, password, catalog_url)
	local scope = provider and browser.root_catalog_stream_sync == true and (cache_key .. ":" .. provider.count) or nil
	local progress = Progress.new(settings, key, acquisition.count, function(records)
		if browser._manager then browser._manager:saveSetting("stream_progress", records) end
	end, scope)
	local position = not use_feed_position and progress:page() or acquisition.last_read
	if not provider or browser.root_catalog_stream_sync ~= true then
		return streamPages(acquisition.href, acquisition.count, choose_page, username, password, position, {
			basic_auth_origin = origin, on_page = function(page) progress:recordPage(page) end, on_flush = function() progress:flush() end,
		})
	end
	local function start(explicit_page)
		if active_viewer then UIManager:close(active_viewer) end
		if active_sync then active_sync:stop() end
		local function allowed()
			if browser.root_catalog_stream_sync ~= true or browser.root_catalog_url ~= catalog_url
				or browser.root_catalog_username ~= username or browser.root_catalog_password ~= password
				or (Http.cacheKey(acquisition.href, username, password, catalog_url) .. ":" .. provider.count) ~= scope then return false end
			local server = browser.servers and Catalog.findByUrl(browser.servers, catalog_url)
			return not browser.servers or (server ~= nil and server.stream_sync == true and server.username == username and server.password == password)
		end
		local sync = Sync.new(progress, provider, allowed)
		active_sync = sync
		local function open(page)
			return streamPages(acquisition.href, acquisition.count, false, username, password, page, {
				basic_auth_origin = catalog_url, sync_owner = sync,
				on_page = function(painted) sync:onPage(painted) end, on_flush = function() sync:pause() end,
				on_resume = function() sync:start(open, progress:page()) end,
				on_close = function()
					sync:stop()
					if active_sync == sync then active_sync = nil end
				end,
			})
		end
		sync:start(open, position, explicit_page)
		return sync.viewer
	end
	if choose_page then return jumpToPage(nil, acquisition.count, start) end
	return start(use_feed_position and Entry.pageNumber(acquisition.last_read) or nil)
end

Stream.openBook = openBook
Stream.streamPages = streamPages
Stream.jumpToPage = jumpToPage
return Stream
