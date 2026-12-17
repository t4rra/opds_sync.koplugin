-- Loads a catalog feed in a cancellable background subprocess for the browser.
local FeedFetch = require("feed.fetch")
local Parser = require("feed.parser")
local Http = require("net.http")
local AuthDocument = require("lib.auth_document")
local AtomMapper = require("feed.atom")
local Opds2Mapper = require("feed.opds2")
local logger = require("logger")
local _ = require("gettext")
local Loader = {}

function Loader.prepare(url, context)
	local state = FeedFetch.newRequestState(context.basic_auth_origin or false)
	context.fetch_state = state
	local ok, result = pcall(function()
		if context.authentication then
			local document, err = Http.fetchAuthDocument(url, context.authentication.source)
			state.errors[#state.errors + 1] = {
				text = document and AuthDocument.describe(document) or err,
				authentication = document ~= nil,
			}
			return { items = {}, state = state }
		end
		local items, facets, search = FeedFetch.genItemTableFromURL(
			url, context.username, context.password, context.debug_callback,
			function(catalog, address)
				local mapper = Parser.isOpds2(catalog) and Opds2Mapper or AtomMapper
				local mapped, mapped_facets, mapped_search = mapper.map(catalog, address, context, context.debug_callback)
				local auth = type(catalog) == "table" and catalog._opdssync_authentication
				if auth then
					mapped[#mapped + 1] = {
						text = _("Authentication information"), url = auth.url, authentication = auth,
					}
				end
				return mapped, mapped_facets, mapped_search
			end,
			state
		)
		return { items = items, facets = facets, search = search, state = state }
	end)
	return ok and result or { error = tostring(result), state = state }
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
