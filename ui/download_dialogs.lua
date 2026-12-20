local CatalogUtils = require("feed.entry")
local Collections = require("collections")
local Downloads = require("downloads")
local Tracking = require("tracking")
local logger = require("logger")

local DownloadDialogs = {}

function DownloadDialogs.download(browser, item, filename, acquisition, filetype)
	local session = browser.session or {}
	local local_path = Downloads.localPath(Downloads.currentDir(), filename, filetype)
	-- The download starts later and catalog navigation may change the browser meanwhile.
	local catalog_url = session.url
	local collection_name = session.collection and session.title or nil
	local sync_dir = browser.settings and browser.settings.sync_dir
	local original_callback = browser.file_downloaded_callback
	local identity = Tracking.identity(item, Tracking.firstAcquisition(item) or acquisition)
	local function afterDownload(file)
		local ok, err = pcall(function()
			if catalog_url and identity and sync_dir then
				if not Tracking.recordDownload(sync_dir, catalog_url, identity, file) then
					logger.warn("DownloadDialogs: could not update book tracking")
				end
			end
			if collection_name then Collections.addFiles(collection_name, { file }) end
		end)
		if not ok then logger.warn("DownloadDialogs: post-download update failed:", err) end
		if original_callback then original_callback(file) end
	end
	Downloads.checkDownloadFile(browser, local_path, acquisition.href, session.username, session.password,
		afterDownload, { metadata = CatalogUtils.getMetadata(item), basic_auth_origin = session.origin })
end

return DownloadDialogs
