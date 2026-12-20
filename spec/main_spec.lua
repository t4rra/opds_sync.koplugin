local helper = require("helper")
local eq, same = assert.equals, assert.same

describe("main", function()
	after_each(helper.reset)

	it("init loads server settings and registers catalogs for HTTP header scoping", function()
		helper.reset()
		local servers = { { title = "Keyed", url = "https://library.example.org/opds", headers = { { name = "X-Api-Key", value = "secret" } } } }
		local storage = {
			data = { servers = servers, pending_syncs = {} },
			readSetting = function(self, key) return self.data[key] end,
			flush = function() end,
		}
		local registered
		local OPDS = helper.load("main", {
			["ui/bidi"] = {},
			["ui/widget/confirmbox"] = {},
			datastorage = { getSettingsDir = function() return "/settings" end },
			dispatcher = { registerAction = function() end },
			["ui/network/manager"] = {},
			["ui.browser"] = {},
			["ui/uimanager"] = {},
			["ui/widget/container/widgetcontainer"] = { extend = function(_, definition) return definition end },
			luasettings = { open = function() return storage end },
			["ui.utils"] = {},
			covers = {},
			["feed.loader"] = {},
			sync = {},
			["net.http"] = { setCatalogs = function(passed) registered = passed end },
		})
		OPDS.ui = { menu = { registerToMainMenu = function() end } }
		OPDS:init()
		same(servers, registered); same(servers, OPDS.servers); same(storage.data.pending_syncs, OPDS.pending_syncs)
		eq(storage, OPDS.opds_settings)
	end)
end)
