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
local _ = require("gettext")
local UIUtils = require("ui.utils")

local LIST = {
	size_presets = { Compact = 8, Regular = 6, Large = 4, ["Extra Large"] = 3 },
	min_cover_height = 48, max_cover_height = 300, book_aspect_ratio = 2 / 3, item_top_padding = 6,
	item_bottom_padding = Device:hasDPad() and math.max(6, Size.line.focus_indicator + Size.padding.default + Size.padding.small) or 6,
	cover_left_margin = 6, cover_right_margin = 8,
}
local GRID = {
	size_presets = { Compact = { columns = 4, target_rows = 3 }, Balanced = { columns = 3, target_rows = 2 }, Spacious = { columns = 2, target_rows = 2 } },
	min_cover_height = 80, max_cover_height = 400, book_aspect_ratio = 2 / 3,
	cell_padding = 6, cell_margin = 10, row_spacing = 12, top_margin = 6, bottom_margin = 6, side_margin = 10, title_lines_max = 2,
}
local COLORS = { black = Blitbuffer.COLOR_BLACK, light_gray = Blitbuffer.COLOR_LIGHT_GRAY }
local function hs(width) return HorizontalSpan:new { width = width } end
local function vs(width) return VerticalSpan:new { width = width } end
local function resolveFonts(s, title_default, info_default)
	s = s or {}
	local title_font = s.title_font or "smallinfofont"
	return title_font, s.title_size or title_default, s.title_bold ~= false,
		s.use_same_font ~= false and title_font or s.info_font or "smallinfofont",
		s.info_size or info_default, s.info_bold or false, s.info_color or "dark_gray"
end
local function gridSettings(menu)
	local s = menu.settings or {}
	return s.grid_size_preset or "Balanced", s.grid_columns or 3, s.grid_border_style or "none", s.grid_border_size or 2, s.grid_border_color or "dark_gray"
end
local function textAreaHeight(title_size, info_size) return math.ceil(title_size * 1.3) * GRID.title_lines_max + math.ceil(info_size * 1.2) + 4 end
local function textWidget(font, size, text, width, color, bold, truncate)
	local face = Font:getFace(font, size)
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
	local grid = self.cell_width ~= nil
	self.dimen = Geom:new { w = grid and self.cell_width or self.width, h = grid and self.cell_height or self.height }
	self.ges_events = { TapSelect = { GestureRange:new { ges = "tap", range = self.dimen } }, HoldSelect = { GestureRange:new { ges = "hold", range = self.dimen } } }
	local cover_widget = coverWidget(self.menu, self.entry, self.cover_width, self.cover_height)
	local title, author = UIUtils.parseTitleAuthor(self.entry)
	local title_font, title_size, title_bold, info_font, info_size, info_bold, info_color = resolveFonts(self.font_settings, 16, 14)
	local color = info_color == "black" and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_DARK_GRAY
	local title_face = Font:getFace(title_font, title_size)
	if grid then
		local text_width, title_height = self.cover_width, math.ceil(title_size * 1.3) * GRID.title_lines_max
		local border = self.border_settings or {}
		local cell_border = border.style == "individual" and (border.size or 2) or 0
		local underline = math.min(Size.line.focus_indicator, GRID.cell_padding)
		local gap_bottom = math.min(Size.padding.tiny, GRID.cell_padding - underline)
		local pad_bottom = math.max(0, GRID.cell_padding - underline - gap_bottom)
		local frame_height = self.cell_height - underline - gap_bottom
		local text_area = math.min(textAreaHeight(title_size, info_size), frame_height - GRID.cell_padding - pad_bottom - cell_border * 2 - self.cover_height - 6)
		local group = VerticalGroup:new {
			align = "center",
			TextBoxWidget:new { text = UIUtils.truncateText(title, title_face, text_width * 2), face = title_face, bold = title_bold, width = text_width, height = title_height, alignment = "center", fgcolor = Blitbuffer.COLOR_BLACK, line_height = 0 },
			vs(4), author and author ~= "" and textWidget(info_font, info_size, author, text_width, color, nil, true) or vs(0),
		}
		self._underline = underlineLine(self.cell_width, underline, self._is_focused)
		local inner_width = self.cell_width - GRID.cell_padding * 2 - cell_border * 2
		local inner_height = frame_height - GRID.cell_padding - pad_bottom - cell_border * 2
		local frame = FrameContainer:new {
			width = self.cell_width, height = frame_height, padding = GRID.cell_padding, padding_bottom = pad_bottom,
			margin = 0, bordersize = cell_border, color = COLORS[border.color or "dark_gray"] or Blitbuffer.COLOR_DARK_GRAY, background = Blitbuffer.COLOR_WHITE,
			CenterContainer:new {
				dimen = Geom:new { w = inner_width, h = inner_height },
				VerticalGroup:new { align = "center", cover_widget, vs(6), TopContainer:new { dimen = Geom:new { w = text_width, h = text_area }, group } },
			},
		}
		self[1] = VerticalGroup:new { align = "left", frame, vs(gap_bottom), self._underline }
		return
	end
	local top, bottom, pad = LIST.item_top_padding, LIST.item_bottom_padding, Size.padding.tiny or 2
	local text_width = self.width - self.cover_width - LIST.cover_left_margin - LIST.cover_right_margin
	local text_height = self.height - top - bottom
	if text_width <= 0 or text_height <= 0 then text_width, text_height = math.max(text_width, 100), math.max(text_height, 50) end
	local group = VerticalGroup:new { align = "left", TextBoxWidget:new { text = UIUtils.truncateText(title, title_face, text_width * 2), face = title_face, width = text_width, alignment = "left", bold = title_bold } }
	local function addLabel(text, size, label_color, bold, truncate)
		group[#group + 1] = vs(pad)
		group[#group + 1] = textWidget(info_font, size, text, text_width, label_color, bold, truncate)
	end
	if author and author ~= "" then addLabel(author, info_size, color, info_bold, true) end
	local series = UIUtils.formatSeriesInfo(self.entry.series, self.entry.series_index)
	if series then addLabel("\u{2756} " .. series, info_size - 1, color, info_bold, true) end
	if self.entry.mandatory then addLabel(self.entry.mandatory, info_size - 2, Blitbuffer.COLOR_LIGHT_GRAY, false, false) end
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
	local settings = menu.settings or {}
	local preset = settings.cover_size_preset or "Regular"
	if preset == "Custom" then
		menu.cover_height = math.floor(Screen:getHeight() * (settings.cover_height_ratio or 0.10))
	else
		local target = LIST.size_presets[preset] or LIST.size_presets.Regular
		menu.cover_height = math.floor((Screen:getHeight() - 100 - (LIST.item_top_padding + LIST.item_bottom_padding) * target) / target)
	end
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
local function setGridDimensions(menu)
	local preset_name, columns, style, border_size = gridSettings(menu)
	local preset = GRID.size_presets[preset_name]
	local target_rows = 2
	if preset then columns, target_rows = preset.columns, preset.target_rows end
	menu.columns = columns
	local border = style == "individual" and border_size * 2 or 0
	menu.cell_width = math.floor((Screen:getWidth() - GRID.side_margin * 2 - GRID.cell_margin * (columns - 1)) / columns)
	local _, title_size, _, _, info_size = resolveFonts(menu.settings, 16, 14)
	local text_area = textAreaHeight(title_size, info_size) + 6
	local target_row = math.floor((Screen:getHeight() - 100 - GRID.top_margin - GRID.bottom_margin - (target_rows - 1) * GRID.row_spacing) / target_rows)
	local cover_from_width = math.floor((menu.cell_width - GRID.cell_padding * 2 - border) / GRID.book_aspect_ratio)
	menu.cover_height = math.max(GRID.min_cover_height, math.min(GRID.max_cover_height, math.min(cover_from_width, target_row - text_area - GRID.cell_padding * 2 - border)))
	menu.cover_width = math.floor(menu.cover_height * GRID.book_aspect_ratio)
	menu.cell_height = menu.cover_height + text_area + GRID.cell_padding * 2 + border
end
local function recalcGrid(menu)
	if not menu.cover_width or not menu.cover_height then menu:setGridDimensions() end
	local available_width = menu.inner_dimen.w - GRID.side_margin * 2
	local row_height = menu.cell_height + GRID.row_spacing
	local available_height = availableHeight(menu, menu.inner_dimen.h) - GRID.top_margin - GRID.bottom_margin
	local rows = math.max(1, math.floor((available_height + GRID.row_spacing) / row_height))
	local used_height = rows * menu.cell_height + (rows - 1) * GRID.row_spacing
	local remaining = available_height - used_height
	if remaining > menu.cell_height * 0.6 then
		local new_rows = rows + 1
		local new_cell_height = math.floor((available_height - (new_rows - 1) * GRID.row_spacing) / new_rows)
		local _, title_size, _, _, info_size = resolveFonts(menu.settings, 16, 14)
		local _, _, style, border_size = gridSettings(menu)
		local border = style == "individual" and border_size * 2 or 0
		local text_area = textAreaHeight(title_size, info_size) + 6
		local new_cover_height = new_cell_height - text_area - GRID.cell_padding * 2 - border
		if new_cover_height >= GRID.min_cover_height then
			menu.cover_height = new_cover_height
			menu.cover_width = math.floor(new_cover_height * GRID.book_aspect_ratio)
			menu.cell_height = new_cell_height
			rows = new_rows
			row_height = menu.cell_height + GRID.row_spacing
		end
	end
	menu.perpage = math.max(1, rows * menu.columns)
	clampPage(menu)
	menu.item_width, menu.item_dimen = available_width, Geom:new { x = 0, y = 0, w = available_width, h = row_height }
end
local function beginUpdate(menu)
	if menu.halt_image_loading then
		menu.halt_image_loading()
		menu.halt_image_loading = nil
	end
	menu.layout = {}
	menu.item_group:clear()
	local old_dimen = menu.dimen and menu.dimen:copy()
	if menu._last_display_mode == "grid" then recalcGrid(menu) else recalcList(menu) end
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
				show_parent = menu.show_parent, menu = menu, font_settings = menu.settings,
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
local function updateGridItems(menu, select_number)
	local old_dimen = beginUpdate(menu)
	local _, _, style, border_size, border_color = gridSettings(menu)
	local hash, line_color = style == "hash", COLORS[border_color] or Blitbuffer.COLOR_DARK_GRAY
	menu._items_to_update = {}
	local offset, rows = (menu.page - 1) * menu.perpage, math.ceil(menu.perpage / menu.columns)
	local total_width = menu.cell_width * menu.columns + GRID.cell_margin * (menu.columns - 1)
	local centering = math.floor((menu.inner_dimen.w - total_width) / 2)
	local function addLine(group, width, height)
		group[#group + 1] = LineWidget:new { dimen = Geom:new { w = width, h = height }, background = line_color }
	end
	for row = 1, rows do
		local row_group, row_cells = HorizontalGroup:new { align = "top" }, {}
		if centering > 0 then row_group[#row_group + 1] = hs(centering) end
		for col = 1, menu.columns do
			local entry_idx = offset + (row - 1) * menu.columns + col
			local entry = menu.item_table[entry_idx]
			if entry then
				entry.idx = entry_idx
				local cell = OPDSCoverItem:new {
					entry = entry, cell_width = menu.cell_width, cell_height = menu.cell_height, cover_width = menu.cover_width, cover_height = menu.cover_height,
					show_parent = menu.show_parent, menu = menu, font_settings = menu.settings,
					border_settings = hash and { style = "none" } or { style = style, size = border_size, color = border_color },
				}
				row_group[#row_group + 1] = cell
				row_cells[#row_cells + 1] = cell
				queueCover(menu, entry, cell)
			else
				row_group[#row_group + 1] = hs(menu.cell_width)
			end
			if col < menu.columns then
				if hash then
					local side = math.floor((GRID.cell_margin - border_size) / 2)
					if side > 0 then row_group[#row_group + 1] = hs(side) end
					addLine(row_group, border_size, menu.cell_height)
					if GRID.cell_margin - border_size - side > 0 then row_group[#row_group + 1] = hs(GRID.cell_margin - border_size - side) end
				else
					row_group[#row_group + 1] = hs(GRID.cell_margin)
				end
			end
		end
		if centering > 0 then row_group[#row_group + 1] = hs(centering) end
		menu.item_group[#menu.item_group + 1] = row_group
		if #row_cells > 0 then menu.layout[#menu.layout + 1] = row_cells end
		if row < rows then
			if hash then
				local line_group = HorizontalGroup:new {}
				if centering > 0 then line_group[#line_group + 1] = hs(centering) end
				addLine(line_group, total_width + border_size * (menu.columns - 1), border_size)
				if centering > 0 then line_group[#line_group + 1] = hs(centering) end
				menu.item_group[#menu.item_group + 1] = line_group
			else
				menu.item_group[#menu.item_group + 1] = vs(GRID.row_spacing)
			end
		end
	end
	finishUpdate(menu, old_dimen, select_number)
end
local OPDSCoverMenu = Menu:extend { title_shrink_font_to_fit = true, _last_mode_had_covers = nil, _last_display_mode = nil }
function OPDSCoverMenu:init()
	self._last_mode_had_covers, self._last_display_mode = nil, nil
	Menu.init(self)
end
function OPDSCoverMenu:_debugLog(...)
	if self.settings and self.settings.debug_mode then require("logger").dbg("OPDS Sync", "CoverMenu:", ...) end
end
function OPDSCoverMenu:handleEvent(event)
	local handler = event.handler
	if handler == "onKeyPress" or handler == "onKeyRepeat" or handler == "onGesture" or handler == "onFocusMove" then CoverLoader.defer(self) end
	return Menu.handleEvent(self, event)
end
function OPDSCoverMenu:setCoverDimensions() setCoverDimensions(self) end
function OPDSCoverMenu:setGridDimensions() setGridDimensions(self) end
function OPDSCoverMenu:_recalculateDimen(no_recalculate_dimen)
	if not self._last_mode_had_covers then return Menu._recalculateDimen(self, no_recalculate_dimen) end
	if self._last_display_mode == "grid" then recalcGrid(self) else recalcList(self) end
end
function OPDSCoverMenu:updateItems(select_number)
	CoverLoader.stopLoading(self)
	if self._cover_memory and self._cover_item_table ~= self.item_table then self._cover_memory:clear() end
	self._cover_item_table = self.item_table
	local has_covers = false
	for __, item in ipairs(self.item_table or {}) do
		if item.cover_url then has_covers = true end
	end
	local display_mode = self.getDisplayMode and self:getDisplayMode() or (self.settings and self.settings.display_mode) or "list"
	self:_debugLog("updateItems - has_covers:", has_covers, "display_mode:", display_mode)
	if not has_covers then
		self.cover_width, self.cover_height, self.cell_width, self.cell_height = nil, nil, nil, nil
		self._items_to_update = nil
		self._last_mode_had_covers, self._last_display_mode = false, nil
		local result = Menu.updateItems(self, select_number)
		CoverLoader.schedulePrefetch(self)
		return result
	end
	self._last_mode_had_covers, self._last_display_mode = true, display_mode == "grid" and "grid" or "list"
	if self._last_display_mode == "grid" then
		self:setGridDimensions()
		updateGridItems(self, select_number)
	else
		self:setCoverDimensions()
		updateListItems(self, select_number)
	end
	CoverLoader.schedulePrefetch(self)
end
function OPDSCoverMenu:getPageInfo()
	local info = (self._last_display_mode == "grid" and "▦ " or "≡ ") .. self.page .. " / " .. self.page_num .. " (" .. self.perpage .. " items"
	return info .. (self._last_display_mode == "grid" and (", " .. (self.columns or 3) .. " cols)") or ")")
end
function OPDSCoverMenu:_loadVisibleCovers()
	local halt = CoverLoader.loadVisibleCovers(self, function(...) self:_debugLog(...) end)
	if halt then self.halt_image_loading = halt end
end
function OPDSCoverMenu:onCloseWidget()
	CoverLoader.cleanup(self)
	Menu.onCloseWidget(self)
end
return OPDSCoverMenu
