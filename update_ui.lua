-- In-app updater UI: manual check, release dialog, install, rollback, weekly automatic check and restart gate.
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local InfoMessage = require("ui/widget/infomessage")
local NetworkMgr = require("ui/network/manager")
local Notification = require("ui/widget/notification")
local TextViewer = require("ui/widget/textviewer")
local TrapWidget = require("ui/widget/trapwidget")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local socketutil = require("socketutil")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template
local OtaUpdater = require("updater")
local ReleaseNotes = require("ui.release_notes")

local UpdateDialog = {}
local E = OtaUpdater.Errors
UpdateDialog.AUTO_CHECK, UpdateDialog.LAST_CHECK, UpdateDialog.ETAG = "ota_auto_check", "ota_last_check", "ota_etag"
UpdateDialog.SKIPPED, UpdateDialog.NOTIFIED, UpdateDialog.ALLOW_DEV = "ota_skipped_version", "ota_notified_version", "ota_allow_dev"
local CHECK_INTERVAL_SECONDS, AUTO_CHECK_DELAY_SECONDS = 7 * 24 * 60 * 60, 2
local CANCELLED, CHECK_BLOCK_TIMEOUT, CHECK_TOTAL_TIMEOUT = "cancelled", 10, 20
local VALID_STATUS, check_generation = { update = true, skipped = true, up_to_date = true, not_modified = true }, 0
local INVALID_UPDATE = _("The update is not valid and was not installed. Nothing was changed.")
local ERROR_TEXT = {
	[E.NETWORK] = _("Could not reach GitHub. Check the connection and try again."),
	[E.TLS] = _("The secure connection to GitHub failed. If the date and time of this device are wrong, correct them and try again."),
	[E.BAD_RESPONSE] = _("GitHub's answer could not be read. Try again later."),
	[E.TOO_LARGE] = _("The update is larger than expected and was not installed."),
	[E.DIGEST_MISMATCH] = _("The downloaded update did not match its checksum and was deleted. Nothing was changed."),
	[E.DEV_INSTALL] = _("OPDS Sync is installed from a development checkout (a link, or a folder with .git in it). Update it with git, or allow updating a development install in Settings → Updates."),
	[E.READ_ONLY] = _("The plugins folder can't be written to, so the update can't be installed."),
	[E.LOW_SPACE] = _("There is not enough free space to install the update."),
	[E.INVALID_ARCHIVE] = INVALID_UPDATE, [E.VALIDATION_FAILED] = INVALID_UPDATE,
	[E.SWAP_FAILED] = _("The update could not be put in place. The installed version was kept."),
	[E.NO_BACKUP] = _("There is no previous version to roll back to."),
	[E.BAD_INSTALL_PATH] = _("OPDS Sync can't tell where it is installed, so it can't update itself."),
	[CANCELLED] = _("Update cancelled. Nothing was changed."),
	[E.RATE_LIMITED] = function(detail)
		return type(detail) == "number"
			and T(_("GitHub's limit on update checks has been reached. Try again after %1."), os.date("%H:%M", detail))
			or _("GitHub's limit on update checks has been reached. Try again in an hour.")
	end,
	[E.HTTP_ERROR] = function(detail) return T(_("GitHub answered with an error (%1). Try again later."), tostring(detail)) end,
	[E.NO_ASSET] = function(detail, page) return T(_("This release can't be installed from here. Download it from its release page instead:\n%1"), page) end,
	[E.ARCHIVE_UNSUPPORTED] = function(detail, page) return T(_("This KOReader can't open zip archives. Install the update by hand from:\n%1"), page) end,
	[E.KOREADER_TOO_OLD] = function(detail) return T(_("This update needs KOReader %1 or newer. Update KOReader first."), tostring(detail)) end,
}
ERROR_TEXT[E.NO_DIGEST] = ERROR_TEXT[E.NO_ASSET]
function UpdateDialog.newUpdater(plugin)
	return OtaUpdater.new { plugin_dir = plugin.path, cache_dir = DataStorage:getDataDir() .. "/cache", total_timeout = true }
end
function UpdateDialog.errorText(err, detail, release)
	local entry = ERROR_TEXT[err]
	if type(entry) == "function" then return entry(detail, release and release.html_url or OtaUpdater.RELEASES_URL) end
	return entry or T(_("The update failed: %1"), tostring(err))
end
local function showError(err, detail, release) UIManager:show(InfoMessage:new { text = UpdateDialog.errorText(err, detail, release) }) end
function UpdateDialog.restartGate()
	if not OtaUpdater.restart_pending then return false end
	UIManager:askForRestart(_("OPDS Sync was updated. Restart KOReader to finish updating."))
	return true
end
local function prepareCheck(updater, state)
	socketutil:set_timeout(CHECK_BLOCK_TIMEOUT, CHECK_TOTAL_TIMEOUT)
	local ok, packet = pcall(function()
		local connected = not not NetworkMgr:isConnected()
		if not connected or not NetworkMgr:isOnline() then return { offline = true, connected = connected } end
		local result, err, detail = updater:check(state)
		return { checked = true, result = result, error = err, detail = detail }
	end)
	socketutil:reset_timeout()
	return ok and packet or { error = E.NETWORK, detail = packet }
end
function UpdateDialog.cancelCheck()
	check_generation = check_generation + 1
	if UpdateDialog._scheduled_check then
		UIManager:unschedule(UpdateDialog._scheduled_check)
		UpdateDialog._scheduled_check = nil
	end
	if UpdateDialog._check_job then UpdateDialog._check_job:cancel() end
end
local function startCheck(plugin, automatic, now)
	local updater, new_err = UpdateDialog.newUpdater(plugin)
	if not updater then
		logger.warn("OPDS Sync OTA: cannot initialize check", new_err)
		if not automatic then showError(new_err) end
		return false
	end
	local generation = check_generation + 1
	check_generation = generation
	local job = { running = true, automatic = automatic }
	local widget = TrapWidget:new { text = not automatic and _("Checking for updates... (tap or press a key to cancel)") or nil, resend_event = automatic }
	local state = automatic and { etag = plugin:getSetting(UpdateDialog.ETAG), skipped_version = plugin:getSetting(UpdateDialog.SKIPPED) } or {}
	UpdateDialog._check_job = job
	function job:cancel()
		if self.cancelled then return end
		self.cancelled = true
		if UpdateDialog._check_job == self then UpdateDialog._check_job = nil end
		UIManager:unschedule(self.timeout)
		if self.running then widget.dismiss_callback() end
		if self.fallback then UIManager:close(self.fallback) end
	end
	function widget:_dismissAndResend(...)
		job.cancelled = true
		return TrapWidget._dismissAndResend(self, ...)
	end
	function widget:handleEvent(event)
		if automatic and (event.handler == "onKeyPress" or event.handler == "onKeyRepeat" or event.handler == "onGesture") then
			return self:_dismissAndResend(event.handler:sub(3), event.args[1])
		end
		return TrapWidget.handleEvent(self, event)
	end
	function widget:onCloseWidget()
		if job.running then job:cancel() end
		return TrapWidget.onCloseWidget(self)
	end
	local function failed(err, detail)
		logger.warn("OPDS Sync OTA: update check failed", err, detail)
		if not automatic then showError(err, detail, type(detail) == "table" and detail or nil) end
	end
	local function deliver(packet)
		if UpdateDialog._check_job ~= job then return end
		UpdateDialog._check_job = nil
		if job.cancelled or generation ~= check_generation or OtaUpdater.restart_pending then return end
		if type(packet) ~= "table" then return failed(E.BAD_RESPONSE, "No result from update worker") end
		if packet.offline then
			if automatic then return end
			if packet.connected then
				NetworkMgr:beforeWifiAction()
			else
				NetworkMgr:beforeWifiAction(function()
					if generation == check_generation and not OtaUpdater.restart_pending then UpdateDialog.checkNow(plugin) end
				end)
			end
			return
		end
		if packet.checked then plugin:saveSetting(UpdateDialog.LAST_CHECK, now or os.time()) end
		local result = packet.result
		if not result then return failed(packet.error or E.BAD_RESPONSE, packet.detail) end
		if type(result) ~= "table" or not VALID_STATUS[result.status] then return failed(E.BAD_RESPONSE, "Invalid update worker result") end
		local release = result.release
		if (result.status == "update" or result.status == "skipped")
			and not (type(release) == "table" and type(release.version) == "string" and type(release.notes) == "string") then
			return failed(E.BAD_RESPONSE, "Invalid release from update worker")
		end
		if result.etag then plugin:saveSetting(UpdateDialog.ETAG, result.etag) end
		if not automatic then
			if result.status == "update" or result.status == "skipped" then
				UpdateDialog.showRelease(plugin, updater, result.release)
			else
				UIManager:show(InfoMessage:new { text = T(_("OPDS Sync %1 is up to date."), updater.current_version), timeout = 3 })
			end
		elseif result.status == "update"
			and plugin:getSetting(UpdateDialog.AUTO_CHECK) ~= false
			and plugin:getSetting(UpdateDialog.SKIPPED) ~= result.release.version
			and plugin:getSetting(UpdateDialog.NOTIFIED) ~= result.release.version then
			plugin:saveSetting(UpdateDialog.NOTIFIED, result.release.version)
			UIManager:show(Notification:new { text = T(_("OPDS Sync %1 is available. Install it from Settings → Updates."), result.release.version) })
		end
	end
	job.timeout = function()
		if UpdateDialog._check_job ~= job then return end
		job:cancel()
		failed(E.NETWORK, "Update check timed out")
	end
	Trapper:wrap(function()
		UIManager:show(widget)
		if not automatic then UIManager:forceRePaint() end
		UIManager:scheduleIn(CHECK_TOTAL_TIMEOUT, job.timeout)
		local completed, packet = Trapper:dismissableRunInSubprocess(function() return prepareCheck(updater, state) end, widget)
		job.running = false
		UIManager:unschedule(job.timeout)
		UIManager:close(widget)
		if job.cancelled then
			if UpdateDialog._check_job == job then UpdateDialog._check_job = nil end
		elseif completed then
			deliver(packet)
		elseif automatic then
			UpdateDialog._check_job = nil
			failed(E.NETWORK, "Could not start update worker")
		else
			logger.warn("OPDS Sync OTA: could not start update worker")
			job.fallback = ConfirmBox:new {
				text = _("Background update checking is unavailable. Check in the foreground instead? Input will pause until checking finishes."),
				ok_text = _("Check"),
				ok_callback = function()
					if not job.cancelled and generation == check_generation then deliver(prepareCheck(updater, state)) end
				end,
				cancel_callback = function() job:cancel() end,
			}
			UIManager:show(job.fallback)
		end
	end)
	return true
end
function UpdateDialog.install(plugin, updater, release)
	if UpdateDialog.restartGate() then return end
	UpdateDialog.cancelCheck()
	local ready, err, detail = updater:preflight(release, { allow_dev = plugin:getSetting(UpdateDialog.ALLOW_DEV) == true })
	if not ready then return showError(err, detail, release) end
	Trapper:wrap(function()
		local info = InfoMessage:new { text = _("Downloading update… (tap to cancel)") }
		UIManager:show(info)
		UIManager:forceRePaint()
		local completed, digest, size, fetch_detail = Trapper:dismissableRunInSubprocess(function() return updater:fetch(release) end, info)
		if completed then UIManager:close(info) end
		if not completed or not digest then
			updater:cleanup()
			if completed then return showError(size, fetch_detail, release) end
			return showError(CANCELLED)
		end
		local installed, apply_err, apply_detail = updater:apply(release, digest, size)
		if not installed then return showError(apply_err, apply_detail, release) end
		plugin:saveSetting(UpdateDialog.SKIPPED, nil)
		UIManager:askForRestart(T(_("OPDS Sync %1 is installed. Restart KOReader to finish updating."), release.version))
	end)
end
function UpdateDialog.showRelease(plugin, updater, release)
	local viewer
	local options = {
		title = T(_("OPDS Sync %1 is available"), release.version),
		text = release.notes ~= "" and release.notes or _("No release notes."),
		buttons_table = { {
			{ text = _("Later"), callback = function() UIManager:close(viewer) end },
			{ text = _("Skip this version"), callback = function()
				plugin:saveSetting(UpdateDialog.SKIPPED, release.version)
				UIManager:close(viewer)
			end },
			{ text = _("Install"), callback = function()
				UIManager:close(viewer)
				UpdateDialog.install(plugin, updater, release)
			end },
		} },
	}
	local ok, rendered = pcall(ReleaseNotes.new, options)
	if ok then
		viewer = rendered
		UIManager:show(viewer)
	else
		logger.warn("OPDS Sync OTA: release notes rendering failed", rendered)
		UIManager:show(ConfirmBox:new {
			text = _("The release notes could not be formatted. View the original notes as plain text?"),
			ok_text = _("View as plain text"),
			ok_callback = function()
				options.text_format, options.force_txt = nil, true
				viewer = TextViewer:new(options)
				UIManager:show(viewer)
			end,
		})
	end
end
function UpdateDialog.checkNow(plugin)
	if UpdateDialog.restartGate() or (UpdateDialog._check_job and not UpdateDialog._check_job.automatic) then return end
	UpdateDialog.cancelCheck()
	startCheck(plugin, false)
end
function UpdateDialog.autoCheck(plugin, now)
	now = now or os.time()
	if plugin:getSetting(UpdateDialog.AUTO_CHECK) == false or OtaUpdater.restart_pending or UpdateDialog._check_job then return false end
	local last = tonumber(plugin:getSetting(UpdateDialog.LAST_CHECK)) or 0
	if last <= now and now - last < CHECK_INTERVAL_SECONDS then return false end
	return startCheck(plugin, true, now)
end
function UpdateDialog.scheduleAutoCheck(plugin)
	if UpdateDialog._scheduled_check then UIManager:unschedule(UpdateDialog._scheduled_check) end
	local function scheduled()
		if UpdateDialog._scheduled_check ~= scheduled then return end
		UpdateDialog._scheduled_check = nil
		local ok, err = pcall(UpdateDialog.autoCheck, plugin)
		if not ok then logger.warn("OPDS Sync OTA: automatic check raised", err) end
	end
	UpdateDialog._scheduled_check = scheduled
	UIManager:scheduleIn(AUTO_CHECK_DELAY_SECONDS, scheduled)
end
function UpdateDialog.rollback(plugin)
	if UpdateDialog.restartGate() then return end
	UpdateDialog.cancelCheck()
	local updater, new_err = UpdateDialog.newUpdater(plugin)
	if not updater then return showError(new_err) end
	UIManager:show(ConfirmBox:new {
		text = _("Roll back to the previous version of OPDS Sync?\n\nThe current version is kept as the backup, so you can switch back."),
		ok_text = _("Roll back"),
		ok_callback = function()
			local ok, err, detail = updater:rollback()
			if not ok then return showError(err, detail) end
			UIManager:askForRestart(_("The previous version of OPDS Sync is back. Restart KOReader to finish."))
		end,
	})
end
function UpdateDialog.hasBackup(plugin)
	local updater = UpdateDialog.newUpdater(plugin)
	return updater ~= nil and updater:hasBackup()
end
function UpdateDialog.cleanupLeftovers(plugin)
	local updater = UpdateDialog.newUpdater(plugin)
	if updater then updater:cleanup() end
end
function UpdateDialog.lastCheckedText(plugin)
	local last = tonumber(plugin:getSetting(UpdateDialog.LAST_CHECK))
	return last and T(_("Last checked: %1"), os.date("%Y-%m-%d %H:%M", last)) or _("Last checked: never")
end
return UpdateDialog
