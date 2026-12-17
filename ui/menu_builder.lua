local ButtonDialog = require("ui/widget/buttondialog")
local CheckButton = require("ui/widget/checkbutton")
local ConfirmBox = require("ui/widget/confirmbox")
local InputDialog = require("ui/widget/inputdialog")
local MultiInputDialog = require("ui/widget/multiinputdialog")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local ffiUtil = require("ffi/util")
local url = require("socket.url")
local util = require("util")
local _ = require("gettext")
local T = ffiUtil.template
local Catalog = require("catalog")
local Http = require("net.http")
local RequestHeaders = require("lib.headers")
local UrlUtils = require("lib.url")
local UIUtils = require("ui.utils")
local ICONS = require("settings").ICONS

local OPDSMenuBuilder = {}
local function anchorFor(browser) return function() return browser.title_bar.left_button.image.dimen end end
local function closeRow(getDialog, text, action)
	return { { text = text, align = "left", callback = function()
		UIManager:close(getDialog())
		action()
	end } }
end
local function viewToggleRow(browser, getDialog)
	local text = browser:getDisplayMode() == "list" and ICONS.GRID_VIEW .. " " .. _("Switch to Grid View") or ICONS.LIST_VIEW .. " " .. _("Switch to List View")
	return closeRow(getDialog, text, function() browser:toggleViewMode() end)
end
local function addCatalogRow(browser, getDialog, catalog_url) return closeRow(getDialog, ICONS.ADD_CATALOG .. " " .. _("Add catalog"), function() browser:addSubCatalog(catalog_url) end) end
function OPDSMenuBuilder.buildOPDSMenu(browser)
	local dialog
	local function getDialog() return dialog end
	local function actionRow(text, action) return closeRow(getDialog, text, action) end
	local function syncRow(text, force)
		return actionRow(text, function()
			NetworkMgr:runWhenConnected(function()
				browser.sync_force = force
				browser:checkSyncDownload()
			end)
		end)
	end
	dialog = ButtonDialog:new {
		shrink_unneeded_width = true, anchor = anchorFor(browser),
		buttons = {
			actionRow(_("Add catalog"), function() browser:addEditCatalog() end), {},
			syncRow(_("Sync all catalogs"), false), syncRow(_("Force sync all catalogs"), true),
			actionRow(_("Set max number of files to sync"), function() browser:setMaxSyncDownload() end),
			actionRow(_("Set sync folder"), function() browser:setSyncDir() end),
			actionRow(_("Set file types to sync"), function() browser:setSyncFiletypes() end),
		},
	}
	return dialog
end
function OPDSMenuBuilder.buildFacetMenu(browser, catalog_url, has_covers)
	local buttons, dialog = {}, nil
	local function getDialog() return dialog end
	if has_covers then
		buttons[#buttons + 1] = viewToggleRow(browser, getDialog)
		buttons[#buttons + 1] = {}
	end
	buttons[#buttons + 1] = addCatalogRow(browser, getDialog, catalog_url)
	buttons[#buttons + 1] = {}
	if browser.search_url then
		buttons[#buttons + 1] = closeRow(getDialog, ICONS.SEARCH .. " " .. _("Search"), function() browser:searchCatalog(browser.search_url) end)
		buttons[#buttons + 1] = {}
	end
	for group_name, facets in ffiUtil.orderedPairs(browser.facet_groups or {}) do
		buttons[#buttons + 1] = { { text = ICONS.FILTER .. " " .. group_name, enabled = false, align = "left" } }
		for __, link in ipairs(facets) do
			local facet_text = link.title
			if link["thr:count"] then facet_text = T(_("%1 (%2)"), facet_text, link["thr:count"]) end
			if link["opds:activeFacet"] == "true" then facet_text = "✓ " .. facet_text end
			buttons[#buttons + 1] = closeRow(getDialog, facet_text, function() browser:updateCatalog(url.absolute(catalog_url, link.href)) end)
		end
		buttons[#buttons + 1] = {}
	end
	dialog = ButtonDialog:new { buttons = buttons, shrink_unneeded_width = true, anchor = anchorFor(browser) }
	return dialog
end
function OPDSMenuBuilder.buildCatalogMenu(browser, catalog_url, has_covers)
	local buttons, dialog = {}, nil
	local function getDialog() return dialog end
	if has_covers then
		buttons[#buttons + 1] = viewToggleRow(browser, getDialog)
		buttons[#buttons + 1] = {}
	end
	buttons[#buttons + 1] = addCatalogRow(browser, getDialog, catalog_url)
	dialog = ButtonDialog:new { buttons = buttons, shrink_unneeded_width = true, anchor = anchorFor(browser) }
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
	local dialog, raw_names, sync_catalog, mirror_sync, stream_sync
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
		new_fields[2] = validated_url_or_error
		new_fields[5], new_fields[6], new_fields[7] = raw_names.checked or nil, sync_catalog.checked or nil, headers
		new_fields[8], new_fields[9] = stream_sync.checked or nil, mirror_sync.checked or nil
		local function save()
			browser:editCatalogFromInput(new_fields, item)
			UIManager:close(dialog)
		end
		if new_fields[8] then
			UIManager:show(ConfirmBox:new {
				ok_text = _("Save and enable"), ok_callback = save,
				text = _("Enable two-way reading progress for supported Kavita and Komga page streams?\n\nChanges to painted pages are sent to the server. Rewinding can reset progress; Kavita's first page can mark a chapter unread. Sending the final page marks a book complete. Conflicts ask which position to use.\n\nClosing or suspending cancels requests and keeps pending changes locally until reopening. These servers cannot guarantee atomic conflict detection. Downloaded books are not synchronized."),
			})
		else
			save()
		end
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
	raw_names = checkButton(_("Use server filenames"), item and item.raw_names)
	sync_catalog = checkButton(_("Sync catalog"), item and item.sync, function()
		if sync_catalog.checked then
			mirror_sync:enable()
		else
			mirror_sync:disable()
		end
	end)
	mirror_sync = checkButton(_("Mirror Sync"), item and item.mirror == true)
	mirror_sync.enabled = item and item.sync and true or false
	stream_sync = checkButton(_("Sync streaming progress"), item and item.stream_sync == true)
	for __, widget in ipairs({ raw_names, sync_catalog, mirror_sync, stream_sync }) do dialog:addWidget(widget) end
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
	return confirmInputDialog(_("Add OPDS catalog"), { input = browser.root_catalog_title .. " - " .. browser.catalog_title }, _("Save"), function(dialog)
		local name = dialog:getInputText()
		if name ~= "" then
			UIManager:close(dialog)
			local username, password = Http.basicCredentialsFor(item_url, browser.root_catalog_url, browser.root_catalog_username, browser.root_catalog_password)
			browser:editCatalogFromInput({ name, item_url, username, password, browser.root_catalog_raw_names, nil, Http.customHeadersFor(item_url) }, nil, true)
		end
	end)
end
function OPDSMenuBuilder.buildSearchDialog(browser, item_url)
	return confirmInputDialog(_("Search OPDS catalog"), { input_hint = _("Alexandre Dumas"), description = _("%s in url will be replaced by your input") }, _("Search"), function(dialog)
		UIManager:close(dialog)
		browser.catalog_title = _("Search results")
		browser:updateCatalog(UrlUtils.buildSearchUrl(item_url, util.urlEncode(dialog:getInputText())))
	end)
end
function OPDSMenuBuilder.hasCovers(item_table)
	for __, item in ipairs(item_table or {}) do
		if item.cover_url then return true end
	end
	return false
end
return OPDSMenuBuilder
