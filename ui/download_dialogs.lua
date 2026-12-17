local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local InputDialog = require("ui/widget/inputdialog")
local NetworkMgr = require("ui/network/manager")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextViewer = require("ui/widget/textviewer")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local url = require("socket.url")
local util = require("util")
local _ = require("gettext")
local CatalogUtils = require("feed.entry")
local Downloads = require("downloads")
local Stream = require("stream")
local UIUtils = require("ui.utils")
local ICONS = require("settings").ICONS

local DownloadDialogBuilder = {}
function DownloadDialogBuilder.download(browser, item, filename, acquisition, filetype, add_to_queue)
	local local_path = Downloads.localPath(browser, filename, filetype, acquisition.href)
	if add_to_queue then
		Downloads.addToQueue(browser, {
			file = local_path, url = acquisition.href, info = CatalogUtils.getDescription(item), metadata = CatalogUtils.getMetadata(item),
			catalog = browser.root_catalog_title, username = browser.root_catalog_username, password = browser.root_catalog_password,
		})
	else
		Downloads.checkDownloadFile(browser, local_path, acquisition.href, browser.root_catalog_username,
			browser.root_catalog_password, browser.file_downloaded_callback, { metadata = CatalogUtils.getMetadata(item) })
	end
end
local function openStream(browser, item, acquisition, choose_page, use_feed_position)
	Stream.openBook(browser, item, acquisition, choose_page, use_feed_position)
	UIManager:close(browser.download_dialog)
end
local function closeAndDownload(browser, item, filename, acquisition, filetype, add_to_queue)
	UIManager:close(browser.download_dialog)
	DownloadDialogBuilder.download(browser, item, filename, acquisition, filetype, add_to_queue)
end
function DownloadDialogBuilder.buildDownloadDialog(browser, item, filename, createTitle)
	local buttons, stream_buttons, download_buttons = {}, nil, {}
	local filename_orig = filename
	for __, acquisition in ipairs(item.acquisitions) do
		if acquisition.count then
			stream_buttons = { {
				{ text = ICONS.STREAM_START .. " " .. _("Page stream"), callback = function() openStream(browser, item, acquisition) end },
				{ text = _("Stream from page") .. " " .. ICONS.STREAM_NEXT, callback = function() openStream(browser, item, acquisition, true) end },
			} }
			if acquisition.last_read then
				stream_buttons[#stream_buttons + 1] = { {
					text = ICONS.STREAM_RESUME .. " " .. _("Resume stream from page") .. " " .. acquisition.last_read,
					callback = function() openStream(browser, item, acquisition, false, true) end,
				} }
			end
		elseif acquisition.type == "borrow" then
			download_buttons[#download_buttons + 1] = { text = _("Borrow"), enabled = false }
		else
			local filetype = Downloads.getFiletype(acquisition)
			if filetype then
				download_buttons[#download_buttons + 1] = {
					text = url.unescape(acquisition.title or string.upper(filetype)) .. ICONS.DOWNLOAD,
					callback = function() closeAndDownload(browser, item, filename, acquisition, filetype, false) end,
					hold_callback = function() closeAndDownload(browser, item, filename, acquisition, filetype, true) end,
				}
			end
		end
	end
	if stream_buttons then
		for __, row in ipairs(stream_buttons) do buttons[#buttons + 1] = row end
		if #download_buttons > 0 then buttons[#buttons + 1] = {} end
	end
	for __, download_button in ipairs(download_buttons) do buttons[#buttons + 1] = { download_button } end
	buttons[#buttons + 1] = {}
	buttons[#buttons + 1] = {
		{ text = _("Choose folder"), callback = function()
			require("ui/downloadmgr"):new {
				onConfirm = function(path)
					logger.dbg("Download folder set to", path)
					G_reader_settings:saveSetting("download_dir", path)
					browser.download_dialog:setTitle(createTitle(path, filename))
				end,
			}:chooseDir(Downloads.currentDir(browser))
		end },
		{ text = _("Change filename"), callback = function()
			local dialog
			dialog = InputDialog:new {
				title = _("Enter filename"), input = filename or filename_orig, input_hint = filename_orig,
				buttons = { {
					UIUtils.cancelButton(function() return dialog end),
					{ text = _("Set filename"), is_enter_default = true, callback = function()
						filename = dialog:getInputValue()
						if filename == "" then filename = filename_orig end
						UIManager:close(dialog)
						browser.download_dialog:setTitle(createTitle(Downloads.currentDir(browser), filename))
					end },
				} },
			}
			UIManager:show(dialog)
			dialog:onShowKeyboard()
		end },
	}
	local cover_link = item.image or item.thumbnail
	local description = CatalogUtils.getDescription(item)
	buttons[#buttons + 1] = {
		{ text = _("Book cover"), enabled = cover_link and true or false, callback = function()
			Stream.streamPages(cover_link, 1, false, browser.root_catalog_username, browser.root_catalog_password, nil,
				{ basic_auth_origin = browser.root_catalog_url or false })
		end },
		{ text = _("Book information"), enabled = description:find("%S") ~= nil, callback = function()
			UIManager:show(TextViewer:new { title = item.text, title_multilines = true, text = description, text_type = "book_info" })
		end },
	}
	return ButtonDialog:new { title = createTitle(Downloads.currentDir(browser), filename), buttons = buttons }
end
function DownloadDialogBuilder.buildDownloadListMenu(download_list_browser)
	local dialog
	local manager = download_list_browser._manager
	local function action(text, callback)
		return { { text = text, callback = function()
			UIManager:close(dialog)
			callback()
		end } }
	end
	dialog = ButtonDialog:new { shrink_unneeded_width = true,
		anchor = function() return download_list_browser.title_bar.left_button.image.dimen end,
		buttons = {
			action(_("Download all"), function() manager:confirmDownloadDownloadList() end),
			action(_("Remove all"), function() manager:confirmClearDownloadList() end),
		},
	}
	return dialog
end
function DownloadDialogBuilder.buildDownloadListItemDialog(download_list_browser, item)
	local manager = download_list_browser._manager
	local dl_item = manager.downloads[item.idx]
	local textviewer
	local function remove_item()
		textviewer:onClose()
		Downloads.removeFromQueue(manager, item.idx)
		table.remove(download_list_browser.item_table, item.idx)
		manager:updateDownloadListItemTable(download_list_browser.item_table)
		manager.download_list_updated = true
		if manager.markDirty then manager:markDirty() elseif manager._manager then manager._manager.updated = true end
	end
	local function run_item_download()
		NetworkMgr:runWhenConnected(function()
			Downloads.checkDownloadFile(manager, dl_item.file, dl_item.url, dl_item.username, dl_item.password, function(local_path)
				remove_item()
				manager.file_downloaded_callback(local_path)
			end, {
				metadata = dl_item.metadata or (dl_item.info and { description = dl_item.info }),
				basic_auth_origin = dl_item.basic_auth_origin or false,
			})
		end)
	end
	local buttons_table = {
		{ { text = _("Remove"), callback = remove_item }, { text = _("Download"), callback = run_item_download } },
		{},
		{
			{ text = _("Remove all"), callback = function()
				textviewer:onClose()
				manager:confirmClearDownloadList()
			end },
			{ text = _("Download all"), callback = function()
				textviewer:onClose()
				manager:confirmDownloadDownloadList()
			end },
		},
	}
	local function bold(text) return TextBoxWidget.PTF_BOLD_START .. text .. TextBoxWidget.PTF_BOLD_END end
	local text = table.concat({
		TextBoxWidget.PTF_HEADER,
		bold(_("Folder")), "\n", util.splitFilePathName(dl_item.file), "\n\n", bold(_("File")), "\n", item.text, "\n\n",
		bold(_("Description")), "\n", dl_item.info or "",
	})
	textviewer = TextViewer:new { title = dl_item.catalog, text = text, text_type = "book_info", buttons_table = buttons_table }
	UIManager:show(textviewer)
	return true
end
function DownloadDialogBuilder.buildDownloadAllConfirmation(browser)
	return ConfirmBox:new {
		text = _("Download all books?\nExisting files will be overwritten."), ok_text = _("Download"),
		ok_callback = function()
			NetworkMgr:runWhenConnected(function()
				Trapper:wrap(function() Downloads.downloadQueue(browser) end)
			end)
		end,
	}
end
function DownloadDialogBuilder.buildClearQueueConfirmation(browser)
	return ConfirmBox:new {
		text = _("Remove all downloads?"), ok_text = _("Remove"),
		ok_callback = function()
			Downloads.clearQueue(browser)
			browser.download_list:close_callback()
		end,
	}
end
return DownloadDialogBuilder
