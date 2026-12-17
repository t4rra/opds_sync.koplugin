local CatalogUtils = require("feed.entry")
local Downloads = require("downloads")

local DownloadDialogs = {}
function DownloadDialogs.download(browser, item, filename, acquisition, filetype)
	local local_path = Downloads.localPath(browser, filename, filetype, acquisition.href)
	Downloads.checkDownloadFile(browser, local_path, acquisition.href, browser.root_catalog_username,
		browser.root_catalog_password, browser.file_downloaded_callback, { metadata = CatalogUtils.getMetadata(item) })
end
return DownloadDialogs
