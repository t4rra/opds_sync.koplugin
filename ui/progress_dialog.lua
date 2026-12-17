-- Dismissable download progress dialog.
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local socket = require("socket")
local UIUtils = require("ui.utils")
local _ = require("gettext")
local T = require("ffi/util").template

local Screen = Device.screen
local UPDATE_INTERVAL, MIN_SPEED_SAMPLE = 0.25, 0.1
local DownloadProgressDialog = InputContainer:extend {
	modal = true, dismissable = true, title = nil, align = "center", vertical_align = "center",
}
local function progressText(done, total, bytes, speed_bps)
	local mb = string.format("%.0f", math.max(bytes or 0, 0) / 1048576)
	local speed = string.format("%.1f", math.max(speed_bps or 0, 0) / 1048576)
	if total and total > 0 then return T(_("%1 of %2 done · %3 MB downloaded · %4 MB/s"), done or 0, total, mb, speed) end
	return T(_("%1 MB downloaded · %2 MB/s"), mb, speed)
end
function DownloadProgressDialog:init()
	self.dimen = Screen:getSize()
	self.done, self.bytes, self.speed = self.done or 0, self.bytes or 0, self.speed or 0
	self.started_at = self.started_at or self:now()
	local width = Screen:getWidth() - Screen:scaleBySize(80)
	self.text_max_width = width
	self.big_face, self.small_face = Font:getFace("ffont"), Font:getFace("smallffont")
	self.stats_widget = TextBoxWidget:new {
		text = progressText(self.done, self.total, self.bytes, self.speed), face = self.big_face, bold = true, width = width, alignment = "center",
	}
	self.title_widget = TextBoxWidget:new {
		text = UIUtils.truncateText(self.book or self.title or _("Downloading…"), self.small_face, width),
		face = self.small_face, alignment = "center", width = width,
	}
	self[1] = FrameContainer:new {
		radius = Size.radius.window, bordersize = Size.border.window, padding = Size.padding.large, background = Blitbuffer.COLOR_WHITE,
		VerticalGroup:new { align = "center", self.stats_widget, self.title_widget },
	}
	if not self.dismissable then return end
	if Device:hasKeys() then
		self.key_events = self.key_events or {}
		self.key_events.AnyKeyPressed = { { Device.input.group.Any } }
	end
	if Device:isTouchDevice() then
		self.ges_events = self.ges_events or {}
		self.ges_events.TapClose = { GestureRange:new { ges = "tap", range = Geom:new { x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() } } }
	end
end
function DownloadProgressDialog:now() return (self.clock or socket.gettime or os.time)() end
function DownloadProgressDialog:repaint()
	local now = os.time()
	if now == self.last_refresh then return end
	self.last_refresh = now
	UIManager:setDirty(self, function() return "fast", self[1].dimen end)
	UIManager:forceRePaint()
end
function DownloadProgressDialog:onCloseWidget() UIManager:setDirty(nil, "ui") end
function DownloadProgressDialog:reportProgress(info)
	info = info or {}
	for __, key in ipairs({ "total", "index", "done" }) do
		if info[key] ~= nil then self[key] = info[key] end
	end
	if info.bytes ~= nil then self.bytes = math.max(info.bytes, 0) end
	local now = self:now()
	self.started_at = self.started_at or now
	if now - self.started_at >= MIN_SPEED_SAMPLE then self.speed = self.bytes / (now - self.started_at) end
	if info.book ~= nil and info.book ~= self.book then
		self.book = info.book
		if self.title_widget then
			self.title_widget:setText(UIUtils.truncateText(self.book or _("Downloading…"), self.small_face, self.text_max_width))
		end
	end
	if self.last_draw_at and now - self.last_draw_at < UPDATE_INTERVAL then return end
	self.last_draw_at = now
	local text = UIUtils.truncateText(progressText(self.done, self.total, self.bytes, self.speed), self.big_face, self.text_max_width)
	if text ~= self.last_progress_text then
		self.last_progress_text = text
		if self.stats_widget then self.stats_widget:setText(text) end
		self:repaint()
	end
end
function DownloadProgressDialog:onDismiss()
	if self.dismiss_callback then self.dismiss_callback() end
	return true
end
DownloadProgressDialog.onTapClose = DownloadProgressDialog.onDismiss
DownloadProgressDialog.onAnyKeyPressed = DownloadProgressDialog.onDismiss
DownloadProgressDialog.formatProgress = progressText
return DownloadProgressDialog
