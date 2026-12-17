local helper = require("helper")

describe("DownloadProgressDialog", function()
	local now, UIManager, DownloadProgressDialog

	local function load_dialog()
		local InputContainer = {}
		function InputContainer:extend(defaults)
			local class = {}
			for key, value in pairs(defaults or {}) do class[key] = value end
			class.__index = class
			setmetatable(class, { __index = InputContainer })
			function class:new(options)
				local instance = setmetatable(options or {}, class)
				if instance.init then instance:init() end
				return instance
			end
			return class
		end
		UIManager = {
			setDirty = function() end,
			forceRePaint = function() end,
		}
		DownloadProgressDialog = helper.load("ui.dialogs.download_progress_dialog", {
			["ffi/blitbuffer"] = { COLOR_WHITE = 0 },
			device = {
				screen = {
					getSize = function() return { w = 1000, h = 1400 } end,
					getWidth = function() return 1000 end,
					getHeight = function() return 1400 end,
					scaleBySize = function(_, size) return size end,
				},
				hasKeys = function() return false end,
				isTouchDevice = function() return false end,
			},
			["ui/font"] = { getFace = function(name) return { name = name } end },
			["ui/widget/container/framecontainer"] = { new = function(_, options) return options end },
			["ui/geometry"] = { new = function(_, options) return options end },
			["ui/gesturerange"] = { new = function(_, options) return options end },
			["ui/widget/container/inputcontainer"] = InputContainer,
			["ui/size"] = {
				radius = { window = 0 },
				border = { window = 0 },
				padding = { large = 0 },
			},
			["ui/widget/textboxwidget"] = {
				new = function(_, options)
					local widget = options
					function widget:setText(text)
						self.text = text
						self.updates = (self.updates or 0) + 1
					end
					return widget
				end,
			},
			["ui/uimanager"] = UIManager,
			["ui/widget/verticalgroup"] = { new = function(_, options) return options end },
			["ui.utils"] = { truncateText = function(text) return text end },
			socket = { gettime = function() return now end },
		})
	end

	before_each(function()
		helper.reset()
		now = 100
		load_dialog()
	end)

	after_each(helper.reset)

	it("shows a batch summary with completed count, downloaded MB and speed", function()
		local dialog = DownloadProgressDialog:new { title = "Downloading… (tap to cancel)", total = 24 }
		assert.equals("0 of 24 done · 0 MB downloaded · 0.0 MB/s", dialog.stats_widget.text)

		now = 100 + 612 / 4.2
		dialog:reportProgress({
			done = 9, total = 24, bytes = 612 * 1048576, book = "Dune.epub",
		})

		assert.equals("9 of 24 done · 612 MB downloaded · 4.2 MB/s", dialog.stats_widget.text)
		assert.equals("Dune.epub", dialog.title_widget.text)
	end)

	it("shows a single download without a count", function()
		local dialog = DownloadProgressDialog:new { title = "Dune.epub", dismissable = false }
		assert.equals("0 MB downloaded · 0.0 MB/s", dialog.stats_widget.text)

		now = 104
		dialog:reportProgress({ bytes = 12 * 1048576, book = "Dune.epub" })

		assert.equals("12 MB downloaded · 3.0 MB/s", dialog.stats_widget.text)
		assert.equals("Dune.epub", dialog.title_widget.text)
	end)

	it("throttles summary redraws but updates the current book promptly", function()
		local dialog = DownloadProgressDialog:new { title = "Downloading… (tap to cancel)", total = 2 }
		dialog:reportProgress({ done = 0, total = 2, bytes = 1 * 1048576, book = "A.epub" })
		local updates = dialog.stats_widget.updates

		now = now + 0.05
		dialog:reportProgress({ done = 0, total = 2, bytes = 2 * 1048576, book = "B.epub" })
		assert.equals("B.epub", dialog.title_widget.text)
		assert.equals(updates, dialog.stats_widget.updates)

		now = now + 0.25
		dialog:reportProgress({ done = 1, total = 2, bytes = 3 * 1048576 })
		assert.equals("1 of 2 done · 3 MB downloaded · 10.0 MB/s", dialog.stats_widget.text)
		assert.is_true(dialog.stats_widget.updates > updates)
	end)
end)
