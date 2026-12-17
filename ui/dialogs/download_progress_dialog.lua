-- Live progress dialog for downloads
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
local Screen = Device.screen
local socket = require("socket")
local UIUtils = require("ui.utils")
local _ = require("gettext")
local T = require("ffi/util").template

local UI_UPDATE_INTERVAL = 0.25
local MIN_SPEED_SAMPLE = 0.1

local DownloadProgressDialog = InputContainer:extend{
	modal = true,
	dismissable = true,
	title = nil,
	align = "center",
	vertical_align = "center",
}

-- Summary line, e.g. "9 of 24 done · 612 MB downloaded · 4.2 MB/s".
-- A single download (no total) omits the count.
local function progressText(done, total, bytes, speed_bps)
	local mb = string.format("%.0f", math.max(bytes or 0, 0) / 1048576)
	local speed = string.format("%.1f", math.max(speed_bps or 0, 0) / 1048576)
	if total and total > 0 then
		return T(_("%1 of %2 done · %3 MB downloaded · %4 MB/s"), done or 0, total, mb, speed)
	end
	return T(_("%1 MB downloaded · %2 MB/s"), mb, speed)
end

local function titleText(title)
	return title or _("Downloading…")
end

function DownloadProgressDialog:init()
	self.dimen = Screen:getSize()

	if self.dismissable then
		if Device:hasKeys() then
			self.key_events.AnyKeyPressed = { { Device.input.group.Any } }
		end
		if Device:isTouchDevice() then
			self.ges_events.TapClose = {
				GestureRange:new{
					ges = "tap",
					range = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() },
				}
			}
		end
	end

	self.done = self.done or 0
	self.bytes = self.bytes or 0
	self.speed = self.speed or 0
	self.started_at = self.started_at or self:now()

	local width = Screen:getWidth() - Screen:scaleBySize(80)
	self.text_max_width = width
	local big_face = Font:getFace("ffont")
	local small_face = Font:getFace("smallffont")
	self.small_face = small_face
	self.big_face = big_face
	-- Fixed-width lines
	-- TextBoxWidget does not clip, so truncate by hand
	self.stats_widget = TextBoxWidget:new {
		text = progressText(self.done, self.total, self.bytes, self.speed),
		face = big_face,
		bold = true,
		width = width,
		alignment = "center",
	}
	self.title_widget = TextBoxWidget:new {
		text = UIUtils.truncateText(titleText(self.book or self.title), small_face, width),
		face = small_face,
		alignment = "center",
		width = width,
	}

	self[1] = FrameContainer:new {
		radius = Size.radius.window,
		bordersize = Size.border.window,
		padding = Size.padding.large,
		background = Blitbuffer.COLOR_WHITE,
		VerticalGroup:new {
			align = "center",
			self.stats_widget,
			self.title_widget,
		},
	}
end

function DownloadProgressDialog:now()
	local clock = self.clock or socket.gettime
	if clock then
		return clock()
	end
	return os.time()
end

-- redraw at most once per second, only the window itself
function DownloadProgressDialog:repaint()
	local now = os.time()
	if now == self.last_refresh then return end
	self.last_refresh = now
	UIManager:setDirty(self, function() return "fast", self[1].dimen end)
	UIManager:forceRePaint()
end

-- nothing repaints what is underneath when this window closes; force it or the frame border lingers on e-ink
function DownloadProgressDialog:onCloseWidget()
	UIManager:setDirty(nil, "ui")
end

--- Update the dialog with cumulative batch progress.
-- @param info table|nil { done, total, bytes, book, index }; omitted fields keep their current value
function DownloadProgressDialog:reportProgress(info)
	info = info or {}
	if info.total ~= nil then
		self.total = info.total
	end
	if info.index ~= nil then
		self.index = info.index
	end
	if info.done ~= nil then
		self.done = info.done
	end
	if info.bytes ~= nil then
		self.bytes = math.max(info.bytes, 0)
	end

	local now = self:now()
	if self.started_at == nil then
		self.started_at = now
	end
	local elapsed = now - self.started_at
	if elapsed >= MIN_SPEED_SAMPLE then
		self.speed = self.bytes / elapsed
	end

	if info.book ~= nil and info.book ~= self.book then
		self.book = info.book
		if self.title_widget then
			self.title_widget:setText(
				UIUtils.truncateText(titleText(self.book), self.small_face, self.text_max_width))
		end
	end

	if self.last_draw_at == nil or now - self.last_draw_at >= UI_UPDATE_INTERVAL then
		self.last_draw_at = now
		local text = UIUtils.truncateText(
			progressText(self.done, self.total, self.bytes, self.speed), self.big_face, self.text_max_width)
		if text ~= self.last_progress_text then
			self.last_progress_text = text
			if self.stats_widget then
				self.stats_widget:setText(text)
			end
			self:repaint()
		end
	end
end

--- Compatibility wrappers for callers of the older progress API.
function DownloadProgressDialog:setBook(title, index, total)
	return self:reportProgress({ book = title, index = index, total = total })
end

function DownloadProgressDialog:reportBytes(bytes)
	return self:reportProgress({ bytes = bytes })
end

-- without a dismiss_callback (plain display) there is nothing to cancel; swallow the tap
function DownloadProgressDialog:onDismiss()
	if self.dismiss_callback then self.dismiss_callback() end
	return true
end

DownloadProgressDialog.onTapClose = DownloadProgressDialog.onDismiss
DownloadProgressDialog.onAnyKeyPressed = DownloadProgressDialog.onDismiss

return DownloadProgressDialog
