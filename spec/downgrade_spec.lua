local helper = require("helper")
local eq, is_nil, is_false = assert.equals, assert.is_nil, assert.is_false

describe("http downgrade callers", function()
	after_each(helper.reset)

	it("feed fetch reports blocked downgrade before the moved-catalog message", function()
		helper.reset()
		local from, to = "https://a.example/feed", "http://a.example/feed"
		local FeedFetch = helper.load("feed.fetch", {
			["feed.parser"] = {},
			["ui/bidi"] = { url = function(value) return value end },
			socketutil = {
				LARGE_BLOCK_TIMEOUT = 1, LARGE_TOTAL_TIMEOUT = 1,
				set_timeout = function() end, reset_timeout = function() end,
			},
			["net.http"] = {
				customHeadersFor = function() end,
				request = function()
					return 1, 301, { location = to }, "Moved", { url = from, blocked_downgrade = { from = from, to = to } }
				end,
				downgradeMessage = function(downgrade) return "blocked " .. downgrade.from .. "->" .. downgrade.to end,
			},
		})
		local state = FeedFetch.newRequestState(false)
		local feed = FeedFetch.fetchFeed(from, nil, nil, nil, state)
		is_nil(feed); eq(1, #state.errors); eq("blocked " .. from .. "->" .. to, state.errors[1].text)
		eq("notice-warning", state.errors[1].icon)
	end)

	it("downloadFile warns on a blocked downgrade and leaves no partial file", function()
		helper.reset()
		local from, to = "https://a.example/book.epub", "http://a.example/book.epub"
		local dir = helper.tmpdir()
		local path, shown = dir .. "/book.epub", nil
		local Downloads = helper.load("downloads", {
			device = { home_dir = "/home", isAndroid = function() return false end },
			["document/documentregistry"] = {},
			docsettings = {},
			ltn12 = {},
			socket = {},
			["socket.http"] = {},
			["ui/bidi"] = {},
			["ui/widget/confirmbox"] = {},
			["ui/widget/infomessage"] = { new = function(_, spec) return spec end },
			["ui/progress_dialog"] = {},
			["ui/trapper"] = {},
			["ui/uimanager"] = {
				show = function(_, widget) shown = widget end,
				close = function() end, scheduleIn = function() end, unschedule = function() end,
			},
			socketutil = {
				FILE_BLOCK_TIMEOUT = 1, FILE_TOTAL_TIMEOUT = 1,
				set_timeout = function() end, reset_timeout = function() end,
			},
			["net.http"] = {
				request = function()
					return 1, 301, { location = to }, "Moved", { url = from, blocked_downgrade = { from = from, to = to } }
				end,
				downgradeMessage = function(downgrade) return "blocked " .. downgrade.from .. "->" .. downgrade.to end,
			},
		})
		local ok = Downloads.downloadFile({ settings = { save_book_description = true } }, path, from, "u", "p", nil, { basic_auth_origin = "https://a.example:443" })
		is_false(ok); eq("notice-warning", shown.icon); eq("blocked " .. from .. "->" .. to, shown.text)
		is_false(helper.exists(path))
	end)
end)
