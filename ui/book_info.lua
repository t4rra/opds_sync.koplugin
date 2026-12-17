-- Book information dialog with cover preview, downloads, streaming and filename options.
local BD = require("ui/bidi")
local Blitbuffer = require("ffi/blitbuffer")
local ButtonDialog = require("ui/widget/buttondialog")
local ButtonTable = require("ui/widget/buttontable")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local ImageWidget = require("ui/widget/imagewidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local InputDialog = require("ui/widget/inputdialog")
local MovableContainer = require("ui/widget/container/movablecontainer")
local RenderImage = require("ui/renderimage")
local ScrollableContainer = require("ui/widget/container/scrollablecontainer")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local TitleBar = require("ui/widget/titlebar")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local logger = require("logger")
local url = require("socket.url")
local util = require("util")
local _ = require("gettext")
local Screen = Device.screen
local T = require("ffi/util").template
local CatalogUtils = require("feed.entry")
local Covers = require("covers")
local CoverLoader = require("cover_loader")
local Downloads = require("downloads")
local Stream = require("stream")
local UIUtils = require("ui.utils")
local DownloadDialogs = require("ui.download_dialogs")
local ICONS = require("settings").ICONS

local BookInfoDialog = {}
local COVER_EVENTS = { onKeyPress = true, onKeyRepeat = true, onGesture = true, onFocusMove = true }
local function closeInfo(browser) UIManager:close(browser.book_info_dialog) end
local function button(text, callback) return { text = text, callback = callback } end
local function closeAndDownload(browser, item, dl, add_to_queue)
	local filename = browser._custom_filename
	closeInfo(browser)
	DownloadDialogs.download(browser, item, filename, dl.acquisition, dl.filetype, add_to_queue)
end
local function openStream(browser, item, acquisition, choose_page, use_feed_position)
	closeInfo(browser)
	Stream.openBook(browser, item, acquisition, choose_page, use_feed_position)
end
local function fullCover(browser, cover_link)
	if not cover_link then return end
	Stream.streamPages(cover_link, 1, false, browser.root_catalog_username, browser.root_catalog_password, nil, { basic_auth_origin = browser.root_catalog_url or false })
end
local function showFormatSelectionDialog(browser, item, downloadable, add_to_queue, parent_dialog)
	local buttons = {}
	for __, dl in ipairs(downloadable) do
		buttons[#buttons + 1] = { button(url.unescape(dl.acquisition.title or string.upper(dl.filetype)), function()
			local filename = browser._custom_filename
			UIManager:close(browser.format_dialog)
			closeInfo(browser)
			DownloadDialogs.download(browser, item, filename, dl.acquisition, dl.filetype, add_to_queue)
		end) }
	end
	buttons[#buttons + 1] = {}
	buttons[#buttons + 1] = { button(_("Cancel"), function() UIManager:close(browser.format_dialog) end) }
	browser.format_dialog = ButtonDialog:new { title = add_to_queue and _("Select format to queue") or _("Select format to download"), buttons = buttons }
	UIManager:show(browser.format_dialog)
end
function BookInfoDialog.showDownloadOptionsDialog(browser, item)
	local filename_orig = UIUtils.defaultFilename(item)
	local current_filename = browser._custom_filename or filename_orig
	browser.options_dialog = ButtonDialog:new { title = T(_("Download Options\n\nFolder: %1\n\nFilename: %2"), BD.dirpath(Downloads.currentDir(browser)), current_filename),
		buttons = {
			{ button(_("Choose folder"), function()
				UIManager:close(browser.options_dialog)
				require("ui/downloadmgr"):new { onConfirm = function(path)
					logger.dbg("Download folder set to", path)
					G_reader_settings:saveSetting("download_dir", path)
				end }:chooseDir(Downloads.currentDir(browser))
			end) },
			{ button(_("Change filename"), function()
				UIManager:close(browser.options_dialog)
				local dialog
				dialog = InputDialog:new {
					title = _("Enter filename"), input = current_filename, input_hint = filename_orig,
					buttons = { {
						UIUtils.cancelButton(function() return dialog end),
						button(_("Reset"), function()
							browser._custom_filename = filename_orig
							UIManager:close(dialog)
						end),
						{ text = _("Set"), is_enter_default = true, callback = function()
							local new_filename = dialog:getInputText()
							if new_filename and new_filename ~= "" then
								browser._custom_filename = util.replaceAllInvalidChars(new_filename)
								logger.dbg("Custom filename set to:", browser._custom_filename)
							end
							UIManager:close(dialog)
						end },
					} },
				}
				UIManager:show(dialog)
				dialog:onShowKeyboard()
			end) },
			{},
			{ button(_("Close"), function() UIManager:close(browser.options_dialog) end) },
		},
	}
	UIManager:show(browser.options_dialog)
	return browser.options_dialog
end
function BookInfoDialog.build(browser, item)
	CoverLoader.defer(browser)
	CoverLoader.stopPrefetch(browser)
	local dialog, cover_batch, halt_cover_loading, dialog_closed = nil, nil, nil, false
	browser._custom_filename = not browser.root_catalog_raw_names and (browser._custom_filename or UIUtils.defaultFilename(item)) or nil
	local pse_acquisition, downloadable, format_labels = nil, {}, {}
	for __, acquisition in ipairs(item.acquisitions) do
		local filetype = not acquisition.count and acquisition.type ~= "borrow" and Downloads.getFiletype(acquisition)
		if acquisition.count then
			pse_acquisition = pse_acquisition or acquisition
			format_labels[#format_labels + 1] = _("Stream") .. " (" .. acquisition.count .. " " .. _("pages") .. ")"
		elseif acquisition.type == "borrow" then
			format_labels[#format_labels + 1] = _("Borrow")
		elseif filetype then
			downloadable[#downloadable + 1] = { acquisition = acquisition, filetype = filetype }
			format_labels[#format_labels + 1] = string.upper(filetype)
		end
	end
	local formats_text = #format_labels > 0 and table.concat(format_labels, ", ") or _("None available")
	local screen_width, screen_height = Screen:getWidth(), Screen:getHeight()
	local dialog_width, dialog_height = math.floor(screen_width * 0.9), math.floor(screen_height * 0.85)
	local cover_height, cover_width = math.floor(screen_height * 0.25), math.floor(screen_height * 0.25 * (2 / 3))
	local cover_link = item.image or item.thumbnail
	local cover_container
	local cover_memory = CoverLoader.getMemory(browser)
	local low_res_cover = cover_memory:get(item)
	local function coverImage(bb) return ImageWidget:new { image = bb, width = cover_width, height = cover_height, scale_factor = 0, alpha = true, image_disposable = false } end
	if low_res_cover or cover_link then
		local cover_widget = low_res_cover and CoverLoader.pinWidget(cover_memory, coverImage(low_res_cover)) or CenterContainer:new {
			dimen = Geom:new { w = cover_width, h = cover_height }, TextWidget:new { text = "📖", face = Font:getFace("cfont", 48) },
		}
		cover_container = InputContainer:new { dimen = Geom:new { w = cover_width, h = cover_height }, cover_widget }
		cover_container.ges_events = { TapCover = { GestureRange:new { ges = "tap", range = cover_container.dimen } } }
		function cover_container:onTapCover()
			fullCover(browser, cover_link)
			return true
		end
		if cover_link then
			local function isCurrent() return not dialog_closed and browser.book_info_dialog == dialog end
			local function updateCover(content)
				if not isCurrent() then return end
				local ok, hi_res_bb = pcall(RenderImage.renderImageData, RenderImage, content, #content, false, cover_width * 2, cover_height * 2)
				if not isCurrent() then
					if ok and hi_res_bb then hi_res_bb:free() end
					return
				end
				if ok and hi_res_bb then
					local release = cover_memory:add(nil, hi_res_bb)
					cover_container:clear()
					cover_container[1] = CoverLoader.pinWidget(cover_memory, coverImage(hi_res_bb))
					release()
					UIManager:setDirty(dialog, "ui")
				end
			end
			local settings = browser.settings or {}
			cover_batch, halt_cover_loading = Covers.loadImages({ cover_link }, function(_, content) updateCover(content) end, browser.root_catalog_username,
				browser.root_catalog_password, settings.cover_cache_enabled ~= false, settings.cover_cache_max_mb, settings.cover_cache_ttl_minutes,
				settings.cover_parallel_downloads ~= false, browser.root_catalog_url or false)
		end
	end
	local face = Font:getFace("x_smallinfofont")
	local info_lines = {}
	local function addInfo(label, value) info_lines[#info_lines + 1] = TextBoxWidget.PTF_BOLD_START .. label .. ":" .. TextBoxWidget.PTF_BOLD_END .. " " .. value .. "\n" end
	if item.author then addInfo(_("Author"), item.author) end
	local series_text = UIUtils.formatSeriesInfo(item.series, item.series_index)
	if series_text then addInfo(_("Series"), series_text) end
	for __, detail in ipairs({ { _("Publisher"), item.publisher }, { _("Published"), item.published }, { _("Language"), item.language } }) do
		if type(detail[2]) == "string" and detail[2] ~= "" then addInfo(detail[1], detail[2]) end
	end
	addInfo(_("Formats"), formats_text)
	local text_width = cover_container and (dialog_width - cover_width - Size.padding.large * 4) or (dialog_width - Size.padding.large * 2)
	local info_widget = TextBoxWidget:new { text = TextBoxWidget.PTF_HEADER .. table.concat(info_lines), width = text_width, face = face, alignment = "left" }
	local header_content = info_widget
	if cover_container then
		header_content = HorizontalGroup:new {
			align = "top",
			CenterContainer:new { dimen = Geom:new { w = cover_width + Size.padding.default * 2, h = cover_height }, cover_container }, info_widget,
		}
	end
	local description_text = CatalogUtils.getDescription(item)
	if not description_text:find("%S") then description_text = _("No description available.") end
	local description_width = dialog_width - Size.padding.large * 4
	local header_height = cover_container and cover_height or info_widget:getSize().h
	local description_height = dialog_height - Size.padding.large * 3 - header_height - Size.padding.large * 8
	local description_widget = ScrollableContainer:new {
		show_parent = browser,
		dimen = Geom:new { w = dialog_width - Size.padding.large * 2, h = math.max(description_height, 100) },
		VerticalGroup:new {
			align = "left", VerticalSpan:new { height = Size.padding.small },
			TextBoxWidget:new { text = TextBoxWidget.PTF_HEADER .. TextBoxWidget.PTF_BOLD_START .. _("Description") .. TextBoxWidget.PTF_BOLD_END, width = description_width, face = face },
			VerticalSpan:new { height = Size.padding.small },
			TextBoxWidget:new { text = description_text, width = description_width, face = face, alignment = "left" },
		},
	}
	local buttons_table = {}
	if pse_acquisition then
		buttons_table[#buttons_table + 1] = {
			button(ICONS.STREAM_START .. " " .. _("Stream"), function() openStream(browser, item, pse_acquisition) end),
			button(_("Stream from page") .. " " .. ICONS.STREAM_NEXT, function() openStream(browser, item, pse_acquisition, true) end),
		}
		if pse_acquisition.last_read then
			local resume_text = ICONS.STREAM_RESUME .. " " .. _("Resume") .. " (" .. pse_acquisition.last_read .. ")"
			buttons_table[#buttons_table + 1] = { button(resume_text, function() openStream(browser, item, pse_acquisition, false, true) end) }
		end
	end
	if #downloadable > 0 then
		local action_row = {}
		if #downloadable == 1 then
			local dl = downloadable[1]
			local download_text = ICONS.DOWNLOAD .. " " .. _("Download") .. " (" .. string.upper(dl.filetype) .. ")"
			action_row[1] = button(download_text, function() closeAndDownload(browser, item, dl, false) end)
			action_row[2] = button("+ " .. _("Queue"), function() closeAndDownload(browser, item, dl, true) end)
		else
			action_row[1] = button(ICONS.DOWNLOAD .. " " .. _("Download…"), function()
				showFormatSelectionDialog(browser, item, downloadable, false, browser.book_info_dialog)
			end)
			action_row[2] = button("+ " .. _("Queue…"), function()
				showFormatSelectionDialog(browser, item, downloadable, true, browser.book_info_dialog)
			end)
		end
		buttons_table[#buttons_table + 1] = action_row
	end
	local options_row = {}
	if cover_link then options_row[#options_row + 1] = button(_("Full Cover"), function() fullCover(browser, cover_link) end) end
	options_row[#options_row + 1] = button(_("Options…"), function() BookInfoDialog.showDownloadOptionsDialog(browser, item) end)
	options_row[#options_row + 1] = button(_("Close"), function() closeInfo(browser) end)
	buttons_table[#buttons_table + 1] = options_row
	local button_table = ButtonTable:new { width = dialog_width - Size.padding.large * 2, buttons = buttons_table, zero_sep = true, show_parent = browser }
	local content = VerticalGroup:new {
		align = "center", VerticalSpan:new { height = Size.padding.default }, header_content,
		VerticalSpan:new { height = Size.padding.default }, description_widget,
		VerticalSpan:new { height = Size.padding.default }, button_table,
	}
	local title_bar = TitleBar:new {
		title = item.title or _("Book Information"), fullscreen = true, width = dialog_width, with_bottom_line = true,
		bottom_line_color = Blitbuffer.COLOR_DARK_GRAY, bottom_line_h_padding = Size.padding.large, close_callback = function() closeInfo(browser) end, show_parent = browser,
	}
	local dialog_frame = FrameContainer:new {
		radius = Size.radius.window, bordersize = Size.border.window, background = Blitbuffer.COLOR_WHITE, padding = 0, margin = 0,
		VerticalGroup:new {
			align = "center", title_bar,
			FrameContainer:new { padding = Size.padding.default, padding_top = 0, margin = 0, bordersize = 0, background = Blitbuffer.COLOR_WHITE, content },
		},
	}
	dialog = InputContainer:new { ignore_events = { "swipe", "pan", "pan_release" } }
	browser.book_info_dialog, dialog.dimen = dialog, Geom:new { w = dialog_width, h = dialog_height }
	dialog.movable = MovableContainer:new { dialog_frame }
	dialog[1] = CenterContainer:new { dimen = Geom:new { w = screen_width, h = screen_height }, dialog.movable }
	button_table.show_parent = dialog
	function dialog:handleEvent(event)
		if COVER_EVENTS[event.handler] then
			CoverLoader.defer(browser)
			if cover_batch then cover_batch:defer() end
		end
		return InputContainer.handleEvent(self, event)
	end
	if Device:hasKeys() then dialog.key_events = { Close = { { Device.input.group.Back } } } end
	dialog.ges_events = { TapClose = { GestureRange:new { ges = "tap", range = Geom:new { x = 0, y = 0, w = screen_width, h = screen_height } } } }
	function dialog:onTapClose(arg, ges)
		if ges.pos:notIntersectWith(self.movable.dimen) then
			UIManager:close(self)
			return true
		end
		return false
	end
	function dialog:onClose()
		UIManager:close(self)
		return true
	end
	function dialog:onCloseWidget()
		if dialog_closed then return end
		dialog_closed = true
		if halt_cover_loading then halt_cover_loading() end
		halt_cover_loading = nil
		if browser.book_info_dialog == self then browser._custom_filename = nil end
		if cover_container then cover_container:clear() end
		UIManager:setDirty(nil, "ui")
	end
	return dialog
end
function BookInfoDialog.show(browser, item) UIManager:show(BookInfoDialog.build(browser, item)) end
return BookInfoDialog
