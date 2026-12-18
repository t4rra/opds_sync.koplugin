local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local InfoMessage = require("ui/widget/infomessage")
local RenderText = require("ui/rendertext")
local Screen = require("device").screen
local Size = require("ui/size")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local util = require("util")
local _ = require("gettext")

local UIUtils = {}

UIUtils.ICONS = {
	ADD_CATALOG = "\u{f067}",
	DOWNLOAD = "\u{2B07}",
}

function UIUtils.parseTitleAuthor(entry)
	local title, author = entry.title, entry.author
	if (not title or title == "") and entry.text then
		local title_part, author_part = entry.text:match("^(.+)%s*%-%s*(.+)$")
		title = title_part or entry.text
		if title_part and (not author or author == "") then author = author_part end
	end
	return title or _("Unknown"), author
end
function UIUtils.formatSeriesInfo(series, series_index)
	return series and series ~= "" and (series_index and series_index ~= "" and (series .. " #" .. series_index) or series) or nil
end
function UIUtils.defaultFilename(item) return util.replaceAllInvalidChars(item.author and (item.author .. " - " .. item.title) or item.title) end
function UIUtils.truncateText(text, face, max_width)
	if not text or text == "" then return text end
	local function width(str) return RenderText:sizeUtf8Text(0, Screen:getWidth(), face, str).x end
	if width(text) <= max_width then return text end
	local chars, ellipsis = util.splitToChars(text), "…"
	local low, high, best, room = 1, #chars, 0, max_width - width("…")
	while low <= high do
		local mid = math.floor((low + high) / 2)
		if width(table.concat(chars, "", 1, mid)) <= room then best, low = mid, mid + 1 else high = mid - 1 end
	end
	local result = table.concat(chars, "", 1, math.max(best, 1))
	local last_space = result:reverse():find(" ")
	if last_space and last_space < 15 then result = result:sub(1, -(last_space + 1)) end
	return result .. ellipsis
end
function UIUtils.createPlaceholderCover(width, height, status)
	local icon, label = "📖", _("No Cover")
	if status == "loading" then icon, label = "⏳", _("Loading...") elseif status == "error" then icon, label = "⚠", _("Failed") end
	local size = math.max(10, math.min(14, math.floor(height / 10)))
	local function labelWidget(text, face, point) return TextWidget:new { text = text, face = Font:getFace(face, point), fgcolor = Blitbuffer.COLOR_DARK_GRAY } end
	return FrameContainer:new {
		width = width, height = height, padding = 0, margin = 0, bordersize = Size.border.default or 2, background = Blitbuffer.COLOR_LIGHT_GRAY,
		CenterContainer:new {
			dimen = Geom:new { w = width, h = height },
			VerticalGroup:new {
				align = "center", labelWidget(icon, "infofont", size * 2),
				VerticalSpan:new { width = size / 2 }, labelWidget(label, "smallinfofont", size),
			},
		},
	}
end
function UIUtils.info(text, timeout) UIManager:show(InfoMessage:new { text = text, timeout = timeout }) end
function UIUtils.cancelButton(getDialog) return { text = _("Cancel"), id = "close", callback = function() UIManager:close(getDialog()) end } end
return UIUtils
