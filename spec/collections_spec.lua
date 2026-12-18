local helper = require("helper")
local eq, same, is_true, is_false = assert.equals, assert.same, assert.is_true, assert.is_false

describe("collections", function()
	after_each(helper.reset)
	local function load(rc)
		helper.reset()
		helper.stub("readcollection", rc)
		return helper.load("collections")
	end

	it("addFiles lazily creates collections, maps files and writes only on new items", function()
		local Collections = load(nil)
		local dir = helper.tmpdir()
		local file1, file2, missing = dir .. "/one.epub", dir .. "/two.epub", dir .. "/missing.epub"
		helper.write(file1, "1"); helper.write(file2, "2")
		is_false(Collections.addFiles("Shelf", { file1 }))
		is_false(Collections.addFiles(42, { file1 }))

		local rc = { coll = {}, addCollection_calls = 0, writes = {}, return_added = 1 }
		function rc:addCollection(name) self.addCollection_calls = self.addCollection_calls + 1; self.coll[name] = {} end
		function rc:addItemsMultiple(map, names) self.map, self.names = map, names; return self.return_added end
		function rc:write(names) self.writes[#self.writes + 1] = names end
		helper.stub("readcollection", rc)
		is_false(Collections.addFiles("Shelf", { missing, dir, 42 }))
		eq(0, rc.addCollection_calls); eq(0, #rc.writes)

		is_true(Collections.addFiles("Shelf", { file1, file2, missing, dir, 42 }))
		same({ [file1] = true, [file2] = true }, rc.map)
		same({ Shelf = true }, rc.names)
		eq(1, rc.addCollection_calls); eq(1, #rc.writes); same({ Shelf = true }, rc.writes[1])

		local existing = { coll = { Shelf = {} }, writes = {}, addCollection_calls = 0, return_added = 0 }
		function existing:addCollection() self.addCollection_calls = self.addCollection_calls + 1 end
		function existing:addItemsMultiple(map, names) self.map, self.names = map, names; return self.return_added end
		function existing:write(names) self.writes[#self.writes + 1] = names end
		helper.stub("readcollection", existing)
		is_false(Collections.addFiles("Shelf", { file1, file2 }))
		same({ [file1] = true, [file2] = true }, existing.map)
		eq(0, existing.addCollection_calls); eq(0, #existing.writes)
		existing.return_added = 1
		is_true(Collections.addFiles("Shelf", { file1 }))
		same({ [file1] = true }, existing.map)
		eq(0, existing.addCollection_calls); eq(1, #existing.writes); same({ Shelf = true }, existing.writes[1])

		helper.stub("readcollection", {})
		is_false(Collections.addFiles("Shelf", { file1 }))
		is_false(Collections.addFiles("   ", { file1 }))
	end)

	it("removeFiles validates the collection and writes once when items are removed", function()
		local Collections = load(nil)
		is_false(Collections.removeFiles("Shelf", { "/removed" }))

		local rc = { coll = {}, writes = {}, remove_calls = {} }
		function rc:removeItem(path, name, no_write)
			self.remove_calls[#self.remove_calls + 1] = { path, name, no_write }
			return path == "/removed"
		end
		function rc:write(names) self.writes[#self.writes + 1] = names end
		helper.stub("readcollection", rc)
		is_false(Collections.removeFiles("Shelf", { "/removed" }))
		eq(0, #rc.remove_calls); eq(0, #rc.writes)

		rc.coll.Shelf = { ["/removed"] = true, ["/kept"] = true }
		is_false(Collections.removeFiles("Other", { "/removed" }))
		is_false(Collections.removeFiles("Shelf", { "/kept", 42 }))
		eq(0, #rc.writes)

		rc.remove_calls = {}
		is_true(Collections.removeFiles("Shelf", { "/removed", "/kept", 42 }))
		same({ { "/removed", "Shelf", true }, { "/kept", "Shelf", true } }, rc.remove_calls)
		eq(1, #rc.writes); same({ Shelf = true }, rc.writes[1])

		rc.writes, rc.remove_calls = {}, {}
		is_false(Collections.removeFiles("Shelf", { "/kept", 42 }))
		same({ { "/kept", "Shelf", true } }, rc.remove_calls)
		eq(0, #rc.writes)
		is_false(Collections.removeFiles("   ", { "/removed" }))

		helper.stub("readcollection", {})
		is_false(Collections.removeFiles("Shelf", { "/removed" }))
	end)

	it("inOtherCollection ignores the excluded collection and fails safe on unknown state", function()
		local Collections = load(nil)
		is_true(Collections.inOtherCollection("/book", "Shelf"))
		is_false(Collections.inOtherCollection(42, "Shelf"))

		local rc = { coll = {}, result = { Shelf = true, Other = true }, calls = {} }
		function rc:getCollectionsWithFile(path)
			self.calls[#self.calls + 1] = path
			return self.result
		end
		helper.stub("readcollection", rc)
		is_true(Collections.inOtherCollection("/book", "Shelf"))
		eq("/book", rc.calls[1])
		rc.result = { Shelf = true }
		is_false(Collections.inOtherCollection("/book", "Shelf"))
		rc.result = {}
		is_false(Collections.inOtherCollection("/book", "Shelf"))
		rc.result = nil
		is_true(Collections.inOtherCollection("/book", "Shelf"))
		function rc:getCollectionsWithFile() error("boom") end
		is_true(Collections.inOtherCollection("/book", "Shelf"))

		helper.stub("readcollection", {})
		is_true(Collections.inOtherCollection("/book", "Shelf"))
		helper.stub("readcollection", { coll = {} })
		is_true(Collections.inOtherCollection("/book", "Shelf"))
	end)
end)
