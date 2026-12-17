local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local CoverLoader = require("cover_loader")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local ImageWidget = require("ui/widget/imagewidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local LineWidget = require("ui/widget/linewidget")
local Menu = require("ui/widget/menu")
local Screen = Device.screen
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local TopContainer = require("ui/widget/container/topcontainer")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local UIUtils = require("ui.utils")

local LIST = {
	target_books_per_page = 6,
	min_cover_height = 48, max_cover_height = 300, book_aspect_ratio = 2 / 3, item_top_padding = 6,
	item_bottom_padding = Device:hasDPad() and math.max(6, Size.line.focus_indicator + Size.padding.default + Size.padding.small) or 6,
	cover_left_margin = 6, cover_right_margin = 8,
}
local TITLE_FONT, TITLE_SIZE = "smallinfofont", 16
local INFO_FONT, INFO_SIZE = "smallinfofont", 14
local function hs(width) return HorizontalSpan:new { width = width } end
local function vs(width) return VerticalSpan:new { width = width } end
local function textWidget(size, text, width, color, bold, truncate)
	local face = Font:getFace(INFO_FONT, size)
	return TextWidget:new { text = truncate and UIUtils.truncateText(text, face, width) or text, face = face, max_width = width, fgcolor = color, bold = bold }
end
local function availableHeight(menu, height)
	height = height - (not menu.is_borderless and 2 or 0)
	if not menu.no_title and menu.title_bar then height = height - menu.title_bar.dimen.h end
	if menu.page_info then height = height - menu.page_info:getSize().h end
	return height
end
local function clampPage(menu)
	menu.page_num = math.ceil(#menu.item_table / menu.perpage)
	if menu.page_num > 0 and menu.page > menu.page_num then menu.page = menu.page_num end
end
local function coverWidget(menu, entry, width, height)
	local memory = CoverLoader.getMemory(menu)
	local cover_bb = memory:get(entry)
	local inner = cover_bb and CoverLoader.pinWidget(memory, ImageWidget:new { image = cover_bb, width = width, height = height, alpha = true, image_disposable = false })
	if not inner then
		local status = entry.cover_url and (entry.lazy_load_cover and "loading" or entry.cover_failed and "error") or "no_cover"
		inner = UIUtils.createPlaceholderCover(width, height, status)
	end
	return CenterContainer:new { dimen = Geom:new { w = width, h = height }, inner }
end
local function underlineLine(width, height, focused) return LineWidget:new { dimen = Geom:new { w = width, h = height }, background = Blitbuffer.COLOR_BLACK, style = focused and "solid" or "none" } end
local OPDSCoverItem = InputContainer:extend {}
function OPDSCoverItem:setFocus(focused)
	self._is_focused = focused
	self._underline.style = focused and "solid" or "none"
	return true
end
function OPDSCoverItem:onFocus() return self:setFocus(true) end
function OPDSCoverItem:onUnfocus() return self:setFocus(false) end
function OPDSCoverItem:update()
	self:clear()
	self:init()
	UIManager:setDirty(self.show_parent, function() return "ui", self.dimen end)
end
function OPDSCoverItem:select(method)
	if not (self.menu and self.menu[method]) then return false end
	self.menu[method](self.menu, self.entry)
	return true
end
function OPDSCoverItem:onTapSelect() return self:select("onMenuSelect") end
function OPDSCoverItem:onHoldSelect() return self:select("onMenuHold") end
function OPDSCoverItem:init()
	self.dimen = Geom:new { w = self.width, h = self.height }
	self.ges_events = { TapSelect = { GestureRange:new { ges = "tap", range = self.dimen } }, HoldSelect = { GestureRange:new { ges = "hold", range = self.dimen } } }
	local cover_widget = coverWidget(self.menu, self.entry, self.cover_width, self.cover_height)
	local title, author = UIUtils.parseTitleAuthor(self.entry)
	local color = Blitbuffer.COLOR_DARK_GRAY
	local title_face = Font:getFace(TITLE_FONT, TITLE_SIZE)
	local top, bottom, pad = LIST.item_top_padding, LIST.item_bottom_padding, Size.padding.tiny or 2
	local text_width = self.width - self.cover_width - LIST.cover_left_margin - LIST.cover_right_margin
	local text_height = self.height - top - bottom
	if text_width <= 0 or text_height <= 0 then text_width, text_height = math.max(text_width, 100), math.max(text_height, 50) end
	local group = VerticalGroup:new { align = "left", TextBoxWidget:new { text = UIUtils.truncateText(title, title_face, text_width * 2), face = title_face, width = text_width, alignment = "left", bold = true } }
	local function addLabel(text, size, label_color, bold, truncate)
		group[#group + 1] = vs(pad)
		group[#group + 1] = textWidget(size, text, text_width, label_color, bold, truncate)
	end
	if author and author ~= "" then addLabel(author, INFO_SIZE, color, false, true) end
	local series = UIUtils.formatSeriesInfo(self.entry.series, self.entry.series_index)
	if series then addLabel("\u{2756} " .. series, INFO_SIZE - 1, color, false, true) end
	if self.entry.mandatory then addLabel(self.entry.mandatory, INFO_SIZE - 2, Blitbuffer.COLOR_LIGHT_GRAY, false, false) end
	local underline = math.min(Size.line.focus_indicator, bottom)
	local gap = math.min(Size.padding.default, bottom - underline)
	self._underline = underlineLine(self.width, underline, self._is_focused)
	local row = HorizontalGroup:new { align = "top", hs(LIST.cover_left_margin), cover_widget, hs(LIST.cover_right_margin), TopContainer:new { dimen = Geom:new { w = text_width, h = text_height }, group } }
	self[1] = FrameContainer:new {
		width = self.width, height = self.height, padding = 0, margin = 0, bordersize = 0, background = Blitbuffer.COLOR_WHITE,
		VerticalGroup:new { align = "left", vs(top), row, vs(bottom - underline - gap), self._underline, vs(gap) },
	}
end
local function setCoverDimensions(menu)
	local target = LIST.target_books_per_page
	menu.cover_height = math.floor((Screen:getHeight() - 100 - (LIST.item_top_padding + LIST.item_bottom_padding) * target) / target)
	menu.cover_height = math.max(LIST.min_cover_height, math.min(LIST.max_cover_height, menu.cover_height))
	menu.cover_width = math.floor(menu.cover_height * LIST.book_aspect_ratio)
end
local function recalcList(menu)
	if not menu.cover_width or not menu.cover_height then menu:setCoverDimensions() end
	local available = availableHeight(menu, menu.inner_dimen.h)
	menu.item_height = menu.cover_height + LIST.item_top_padding + LIST.item_bottom_padding
	menu.perpage = math.max(1, math.floor(available / menu.item_height))
	local remaining = available - menu.perpage * menu.item_height
	if remaining > menu.item_height * 0.7 then
		local new_items = menu.perpage + 1
		local new_item_height = math.floor(available / new_items)
		local new_cover_height = new_item_height - LIST.item_top_padding - LIST.item_bottom_padding
		if new_cover_height >= LIST.min_cover_height then
			menu.cover_height = new_cover_height
			menu.cover_width = math.floor(new_cover_height * LIST.book_aspect_ratio)
			menu.item_height = new_item_height
			menu.perpage = new_items
		end
	end
	clampPage(menu)
	menu.item_width, menu.item_dimen = menu.inner_dimen.w, Geom:new { x = 0, y = 0, w = menu.inner_dimen.w, h = menu.item_height }
end
local function beginUpdate(menu)
	if menu.halt_image_loading then
		menu.halt_image_loading()
		menu.halt_image_loading = nil
	end
	menu.layout = {}
	menu.item_group:clear()
	local old_dimen = menu.dimen and menu.dimen:copy()
	recalcList(menu)
	menu.page_info:resetLayout()
	menu.return_button:resetLayout()
	return old_dimen
end
local function finishUpdate(menu, old_dimen, select_number)
	menu:updatePageInfo(select_number)
	UIManager:setDirty(menu.show_parent, function() return "ui", old_dimen and old_dimen:combine(menu.dimen) or menu.dimen end)
	if menu.page_info_text then menu.page_info_text:setText(menu:getPageInfo()) end
	if #menu._items_to_update > 0 then
		menu._scheduled_cover_load = function() menu:_loadVisibleCovers() end
		UIManager:scheduleIn(1, menu._scheduled_cover_load)
	end
end
local function queueCover(menu, entry, widget)
	if entry.cover_url and entry.lazy_load_cover and not entry.cover_bb then
		menu._items_to_update[#menu._items_to_update + 1] = { entry = entry, widget = widget }
	end
end
local function updateListItems(menu, select_number)
	local old_dimen = beginUpdate(menu)
	menu._items_to_update = {}
	local offset = (menu.page - 1) * menu.perpage
	for i = 1, menu.perpage do
		local entry_idx = offset + i
		local entry = menu.item_table[entry_idx]
		if entry then
			entry.idx = entry_idx
			local width = menu.content_width or Screen:getWidth()
			local item = OPDSCoverItem:new {
				entry = entry, width = width, height = menu.item_height, cover_width = menu.cover_width, cover_height = menu.cover_height,
				show_parent = menu.show_parent, menu = menu,
			}
			menu.item_group[#menu.item_group + 1] = item
			if i < menu.perpage and entry_idx < #menu.item_table then
				menu.item_group[#menu.item_group + 1] = LineWidget:new { dimen = Geom:new { w = width, h = Size.line.thin }, background = Blitbuffer.COLOR_DARK_GRAY }
			end
			menu.layout[#menu.layout + 1] = { item }
			queueCover(menu, entry, item)
		end
	end
	finishUpdate(menu, old_dimen, select_number)
end
local OPDSCoverMenu = Menu:extend { title_shrink_font_to_fit = true, _last_mode_had_covers = nil }
function OPDSCoverMenu:init()
	self._last_mode_had_covers = nil
	Menu.init(self)
end
function OPDSCoverMenu:handleEvent(event)
	local handler = event.handler
	if handler == "onKeyPress" or handler == "onKeyRepeat" or handler == "onGesture" or handler == "onFocusMove" then CoverLoader.defer(self) end
	return Menu.handleEvent(self, event)
end
function OPDSCoverMenu:setCoverDimensions() setCoverDimensions(self) end
function OPDSCoverMenu:_recalculateDimen(no_recalculate_dimen)
	if not self._last_mode_had_covers then return Menu._recalculateDimen(self, no_recalculate_dimen) end
	recalcList(self)
end
function OPDSCoverMenu:updateItems(select_number)
	CoverLoader.stopLoading(self)
	if self._cover_memory and self._cover_item_table ~= self.item_table then self._cover_memory:clear() end
	self._cover_item_table = self.item_table
	local has_covers = false
	for __, item in ipairs(self.item_table or {}) do
		if item.cover_url then has_covers = true end
	end
	if not has_covers then
		self.cover_width, self.cover_height = nil, nil
		self._items_to_update = nil
		self._last_mode_had_covers = false
		return Menu.updateItems(self, select_number)
	end
	self._last_mode_had_covers = true
	self:setCoverDimensions()
	updateListItems(self, select_number)
end
function OPDSCoverMenu:getPageInfo()
	return "≡ " .. self.page .. " / " .. self.page_num .. " (" .. self.perpage .. " items)"
end
function OPDSCoverMenu:_loadVisibleCovers()
	local halt = CoverLoader.loadVisibleCovers(self)
	if halt then self.halt_image_loading = halt end
end
function OPDSCoverMenu:onCloseWidget()
	CoverLoader.cleanup(self)
	Menu.onCloseWidget(self)
end
return OPDSCoverMenu
