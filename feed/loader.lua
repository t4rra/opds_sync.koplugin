-- Loads a catalog feed in a cancellable background subprocess for the browser.
local FeedFetch = require("feed.fetch")
local Parser = require("feed.parser")
local AtomMapper = require("feed.atom")
local Opds2Mapper = require("feed.opds2")
local logger = require("logger")
local _ = require("gettext")
local Loader = {}

function Loader.prepare(url, context)
	local state = FeedFetch.newRequestState(context.basic_auth_origin or false)
	local ok, result = pcall(function()
		local items = FeedFetch.genItemTableFromURL(
			url, context.username, context.password,
			function(catalog, address)
				if Parser.isOpds2(catalog) then return Opds2Mapper.map(catalog, address, context) end
				return AtomMapper.map(catalog, address)
			end,
			state
		)
		return { items = items, state = state }
	end)
	return ok and result or { error = tostring(result), state = state }
end

function Loader.loadItems(item_url, context)
	local packet = Loader.prepare(item_url, context)
	if packet.state then FeedFetch.applyRequestState(packet.state) end
	return packet.items or {}
end

function Loader.start(url, context, callback)
	local ConfirmBox = require("ui/widget/confirmbox")
	local InfoMessage = require("ui/widget/infomessage")
	local TrapWidget = require("ui/widget/trapwidget")
	local Trapper = require("ui/trapper")
	local UIManager = require("ui/uimanager")
	local job = {
		running = true,
		cancelled = false,
		widget = TrapWidget:new { text = _("Loading catalog... (tap or press a key to cancel)") },
	}
	local widget = job.widget
	local function deliver(packet)
		if job.cancelled then return end
		if type(packet) == "table" then
			FeedFetch.applyRequestState(packet.state)
			if not packet.error then return callback(packet) end
		end
		logger.warn(
			"OPDS Sync ERROR:", "CatalogLoader:",
			type(packet) == "table" and packet.error or "Catalog subprocess returned no result"
		)
		UIManager:show(InfoMessage:new { text = _("Catalog loading failed. Please try again.") })
		callback(nil)
	end
	function job:cancel()
		if self.cancelled then return true end
		self.cancelled = true
		if self.running then widget.dismiss_callback() end
		if self.fallback then UIManager:close(self.fallback) end
		return true
	end
	for _, name in ipairs({
		"onAnyKeyPressed", "onTapDismiss", "onHoldDismiss", "onSwipeDismiss", "onPanReleaseDismiss",
	}) do
		widget[name] = function() return job:cancel() end
	end
	function widget:onCloseWidget()
		if job.running then job:cancel() end
		return TrapWidget.onCloseWidget(self)
	end
	Trapper:wrap(function()
		UIManager:show(widget)
		UIManager:forceRePaint()
		local completed, packet = Trapper:dismissableRunInSubprocess(function()
			return Loader.prepare(url, context)
		end, widget)
		job.running = false
		UIManager:close(widget)
		if job.cancelled then return callback(nil, true) end
		if completed then return deliver(packet) end
		logger.warn("OPDS Sync ERROR:", "CatalogLoader:", "Could not start catalog subprocess")
		job.fallback = ConfirmBox:new {
			text = _("Background catalog loading is unavailable. Load in the foreground instead? Input will pause until loading finishes."),
			ok_text = _("Load"),
			ok_callback = function()
				if not job.cancelled then deliver(Loader.prepare(url, context)) end
			end,
			cancel_callback = function() callback(nil, job:cancel()) end,
		}
		UIManager:show(job.fallback)
	end)
	return job
end

return Loader
