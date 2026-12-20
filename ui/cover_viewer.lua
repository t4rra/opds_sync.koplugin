-- Minimal single-image viewer for cover links.
local ImageViewer = require("ui/widget/imageviewer")
local InfoMessage = require("ui/widget/infomessage")
local RenderImage = require("ui/renderimage")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local Http = require("net.http")
local _ = require("gettext")

local CoverViewer = {}

local function showError(text) UIManager:show(InfoMessage:new { text = text }) end

function CoverViewer.show(cover_url, session)
	if type(cover_url) ~= "string" or cover_url == "" then return end
	session = session or {}
	Trapper:wrap(function()
		local info = InfoMessage:new { text = _("Loading cover… (tap to cancel)") }
		UIManager:show(info)
		UIManager:forceRePaint()
		local completed, content = Trapper:dismissableRunInSubprocess(function()
			local ok, data = Http.fetch(cover_url, nil, nil, session.username, session.password, session.origin)
			return ok and data or nil
		end, info)
		if completed then UIManager:close(info) end
		if not completed then return end
		if type(content) ~= "string" or content == "" then return showError(_("Could not load this cover.")) end
		local ok, image = pcall(RenderImage.renderImageData, RenderImage, content, #content, false)
		if not ok or not image then return showError(_("Could not display this cover.")) end
		UIManager:show(ImageViewer:new {
			image = image, fullscreen = true, with_title_bar = false, image_disposable = true,
		})
	end)
end

return CoverViewer
