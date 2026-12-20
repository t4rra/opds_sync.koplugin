local helper = require("helper")
local eq, is_true, is_false, is_nil = assert.equals, assert.is_true, assert.is_false, assert.is_nil

local function blitbuffer(stride, h)
	local bb = { stride = stride, h = h, freed = false }
	function bb:free() self.freed = true end
	return bb
end

describe("covers", function()
	after_each(helper.reset)

	it("memory pins covers, budgets decoded bytes and evicts least recently used", function()
		helper.reset()
		local Covers = helper.load("covers")
		local memory = Covers.Memory:new(8)
		local first, second = {}, {}
		local b1, b2 = blitbuffer(4, 2), blitbuffer(4, 2)
		local release1 = memory:add(first, b1)
		eq(b1, memory:get(first)); is_false(first.lazy_load_cover); eq(8, memory.bytes)
		release1()
		eq(b1, memory:get(first))

		local release2 = memory:add(second, b2)
		eq(b2, memory:get(second)); is_true(b1.freed); is_nil(memory:get(first)); is_nil(first.cover_bb); is_true(first.lazy_load_cover)
		eq(8, memory.bytes)
		release2(); eq(8, memory.bytes)

		local pinned = memory:pin(b2)
		local third = {}
		local b3 = blitbuffer(4, 2)
		local release3 = memory:add(third, b3)
		eq(16, memory.bytes); is_true(memory:get(second) == b2); is_true(memory:get(third) == b3)
		release3(); is_true(b3.freed); is_true(memory:get(second) == b2); eq(8, memory.bytes)
		pinned(); eq(8, memory.bytes)
		is_false(b2.freed)
		memory:clear(); is_true(b2.freed); eq(0, memory.bytes)
	end)
end)
