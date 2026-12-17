-- Decodes JSON text into plain Lua tables; rapidjson is preferred, LuaJSON is the fallback.
-- Null sentinels are dropped from objects and compacted out of arrays.
local Json = {}
local BOM = "\239\187\191"
local MAX_DEPTH = 200

local function isCallable(value)
	local metatable = type(value) == "table" and getmetatable(value)
	return type(value) == "function" or (type(metatable) == "table" and metatable.__call ~= nil)
end

local null, decode
for __, name in ipairs({ "rapidjson", "json" }) do
	local ok, mod = pcall(require, name)
	if ok and type(mod) == "table" and isCallable(mod.decode) then
		null = name == "rapidjson" and mod.null or (mod.util and mod.util.null)
		decode = mod.decode
		break
	end
end

local function scrub(value, depth)
	if value == null then return nil end
	if type(value) ~= "table" then return value end
	if depth > MAX_DEPTH then error("JSON nested too deeply", 0) end
	local result, length = {}, #value
	for i = 1, length do
		local item = scrub(value[i], depth + 1)
		if item ~= nil then result[#result + 1] = item end
	end
	for key, item in pairs(value) do
		if type(key) ~= "number" or key < 1 or key > length or key % 1 ~= 0 then result[key] = scrub(item, depth + 1) end
	end
	return result
end

function Json.decode(text)
	if type(text) ~= "string" then return nil, "no JSON text" end
	text = text:sub(1, 3) == BOM and text:sub(4) or text
	if not text:find("%S") then return nil, "empty JSON text" end
	if not decode then return nil, "no JSON decoder available" end
	local ok, decoded, decode_err = pcall(decode, text)
	if not ok then return nil, tostring(decoded) end
	if decoded == nil or (null ~= nil and decoded == null) then
		return nil, decode_err and tostring(decode_err) or "JSON text decodes to nothing"
	end
	local ok_scrub, result = pcall(scrub, decoded, 1)
	if not ok_scrub then return nil, tostring(result) end
	return result
end

return Json
