local ButtonDialog = require("ui/widget/buttondialog")
local CheckButton = require("ui/widget/checkbutton")
local InputDialog = require("ui/widget/inputdialog")
local MultiInputDialog = require("ui/widget/multiinputdialog")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local ffiUtil = require("ffi/util")
local _ = require("gettext")
local T = ffiUtil.template
local Catalog = require("catalog")
local Http = require("net.http")
local RequestHeaders = require("lib.headers")
local UIUtils = require("ui.utils")

local OPDSMenuBuilder = {}
local function anchorFor(browser) return function() return browser.title_bar.left_button.image.dimen end end
local function closeRow(getDialog, text, action)
	return { { text = text, align = "left", callback = function()
		UIManager:close(getDialog())
		action()
	end } }
end
local function addCatalogRow(browser, getDialog, catalog_url) return closeRow(getDialog, UIUtils.ICONS.ADD_CATALOG .. " " .. _("Add catalog"), function() browser:addSubCatalog(catalog_url) end) end
function OPDSMenuBuilder.buildOPDSMenu(browser)
	local dialog
	local function getDialog() return dialog end
	local function actionRow(text, action) return closeRow(getDialog, text, action) end
	dialog = ButtonDialog:new {
		shrink_unneeded_width = true, anchor = anchorFor(browser),
		buttons = {
			actionRow(_("Add catalog"), function() browser:addEditCatalog() end), {},
			actionRow(_("Sync"), function()
				NetworkMgr:runWhenConnected(function()
					browser:checkSyncDownload()
				end)
			end),
			actionRow(_("Set sync folder"), function() browser:setSyncDir() end),
		},
	}
	return dialog
end
function OPDSMenuBuilder.buildCatalogMenu(browser, catalog_url)
	local dialog
	local function getDialog() return dialog end
	dialog = ButtonDialog:new { buttons = { addCatalogRow(browser, getDialog, catalog_url) }, shrink_unneeded_width = true, anchor = anchorFor(browser) }
	return dialog
end
local HEADER_ERRORS = {
	name = "Line %1: invalid header name", reserved = "Line %1: %2 cannot be set here",
	value = "Line %1: missing or invalid header value", duplicate = "Line %1: %2 is listed more than once",
}
function OPDSMenuBuilder.buildCatalogEditDialog(browser, item)
	local fields = {
		{ hint = _("Catalog name") }, { hint = _("Catalog URL") },
		{ hint = _("Username (optional)") }, { hint = _("Password (optional)"), text_type = "password" },
	}
	if item then fields[1].text, fields[2].text, fields[3].text, fields[4].text = item.text, item.url, item.username, item.password end
	local headers = RequestHeaders.copy(item and item.headers) or {}
	local dialog, sync_catalog, mirror_sync, collection_catalog
	local function headersButtonText() return #headers == 0 and _("Headers") or T(_("Headers (%1)"), #headers) end
	local function editHeaders()
		local headers_dialog
		headers_dialog = InputDialog:new {
			title = _("Custom HTTP headers"), input = RequestHeaders.format(headers), input_hint = _("Name: value"),
			description = _("One header per line, as Name: value. They are only sent to this catalog's server."),
			allow_newline = true, use_available_height = true,
			buttons = { {
				UIUtils.cancelButton(function() return headers_dialog end),
				{ text = _("OK"), callback = function()
					local list, line_number, reason, name = RequestHeaders.parse(headers_dialog:getInputText())
					if not list then
						local template = HEADER_ERRORS[reason] or "Line %1: write the header as Name: value"
						UIUtils.info(T(_(template), line_number, name), 5)
						return
					end
					headers = list
					UIManager:close(headers_dialog)
					local header_button = dialog.button_table:getButtonById("headers")
					header_button:setText(headersButtonText(), header_button.width)
					UIManager:setDirty(dialog, "ui")
				end },
			} },
		}
		UIManager:show(headers_dialog)
		headers_dialog:onShowKeyboard()
	end
	local function saveFields()
		local new_fields = dialog:getFields()
		local is_valid, validated_url_or_error = Catalog.validateUrl(new_fields[2])
		if not is_valid then
			UIUtils.info(_("Invalid URL: ") .. validated_url_or_error, 3)
			return
		end
		if not new_fields[1] or new_fields[1]:match("^%s*$") then
			UIUtils.info(_("Catalog name cannot be empty"), 3)
			return
		end
		browser:editCatalogFromInput({
			title = new_fields[1], url = validated_url_or_error,
			username = new_fields[3], password = new_fields[4],
			sync = sync_catalog.checked or nil, headers = headers,
			mirror = mirror_sync.checked or nil, collection = collection_catalog.checked or nil,
		}, item)
		UIManager:close(dialog)
	end
	dialog = MultiInputDialog:new {
		title = item and _("Edit OPDS catalog") or _("Add OPDS catalog"), fields = fields,
		buttons = { {
			UIUtils.cancelButton(function() return dialog end),
			{ text_func = headersButtonText, id = "headers", callback = editHeaders },
			{ text = _("Save"), callback = saveFields },
		} },
	}
	local function checkButton(text, checked, callback) return CheckButton:new { text = text, checked = checked, parent = dialog, callback = callback } end
	sync_catalog = checkButton(_("Sync catalog"), item and item.sync, function()
		if sync_catalog.checked then
			mirror_sync:enable()
		else
			mirror_sync:disable()
		end
	end)
	mirror_sync = checkButton(_("Mirror sync"), item and item.mirror == true)
	collection_catalog = checkButton(_("Create collection"), item and item.collection == true)
	if not (item and item.sync) then
		mirror_sync:disable()
	end
	for __, widget in ipairs({ sync_catalog, mirror_sync, collection_catalog }) do dialog:addWidget(widget) end
	return dialog
end
local function confirmInputDialog(title, opts, confirm_text, onConfirm)
	local dialog
	dialog = InputDialog:new {
		title = title, input = opts.input, input_hint = opts.input_hint, description = opts.description,
		buttons = { {
			UIUtils.cancelButton(function() return dialog end),
			{ text = confirm_text, is_enter_default = true, callback = function() onConfirm(dialog) end },
		} },
	}
	return dialog
end
function OPDSMenuBuilder.buildSubCatalogDialog(browser, item_url)
	local session = browser.session or {}
	local catalog_title = browser.catalog_title or ""
	return confirmInputDialog(_("Add OPDS catalog"), { input = (session.title or catalog_title) .. " - " .. catalog_title }, _("Save"), function(dialog)
		local name = dialog:getInputText()
		if name ~= "" then
			UIManager:close(dialog)
			local username, password = Http.basicCredentialsFor(item_url, session.url, session.username, session.password)
			browser:editCatalogFromInput({
				title = name, url = item_url, username = username, password = password,
				headers = Http.customHeadersFor(item_url),
			}, nil, true)
		end
	end)
end
function OPDSMenuBuilder.hasCovers(item_table)
	for __, item in ipairs(item_table or {}) do
		if item.cover_url then return true end
	end
	return false
end
return OPDSMenuBuilder
