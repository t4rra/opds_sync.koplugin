-- Semantic Versioning 2.0.0; core numbers stay below 2^31 for exactness on 32-bit devices.
local Semver = {}
local MAX_CORE_DIGITS = 9

local function order(a, b)
	return a == b and 0 or (a < b and -1 or 1)
end

local function parseCoreNumber(text)
	if type(text) ~= "string" or #text > MAX_CORE_DIGITS or (#text > 1 and text:sub(1, 1) == "0") then return nil end
	return tonumber(text)
end

local function parseIdentifiers(text, allow_leading_zero)
	if not text then return {} end
	local identifiers = {}
	for identifier in (text .. "."):gmatch("([^.]*)%.") do
		local valid = identifier:find("^[0-9A-Za-z-]+$") ~= nil
			and (allow_leading_zero or not identifier:find("^0[0-9]+$"))
		if not valid then return nil end
		identifiers[#identifiers + 1] = identifier
	end
	return identifiers
end

function Semver.parse(text)
	if type(text) ~= "string" then return nil end
	text = text:match("^%s*(.-)%s*$"):gsub("^[vV]", "")
	local rest, build = text:match("^([^+]*)%+(.*)$")
	rest = rest or text
	local core, prerelease = rest:match("^([^%-]*)-(.*)$")
	rest = core or rest
	local major, minor, patch = rest:match("^([0-9]+)%.([0-9]+)%.([0-9]+)$")
	major = parseCoreNumber(major)
	minor = parseCoreNumber(minor)
	patch = parseCoreNumber(patch)
	prerelease = parseIdentifiers(prerelease, false)
	build = parseIdentifiers(build, true)
	if not (major and minor and patch and prerelease and build) then return nil end
	return { major = major, minor = minor, patch = patch, prerelease = prerelease, build = build }
end

local function compareIdentifiers(a, b)
	local a_numeric, b_numeric = a:find("^[0-9]+$") ~= nil, b:find("^[0-9]+$") ~= nil
	if a_numeric ~= b_numeric then return a_numeric and -1 or 1 end
	if a_numeric and #a ~= #b then return #a < #b and -1 or 1 end
	return order(a, b)
end

function Semver.compare(a, b)
	local left, right = Semver.parse(a), Semver.parse(b)
	if not (left and right) then return nil end
	for __, field in ipairs({ "major", "minor", "patch" }) do
		local result = order(left[field], right[field])
		if result ~= 0 then return result end
	end
	local lp, rp = left.prerelease, right.prerelease
	if #lp == 0 or #rp == 0 then return #lp == 0 and (#rp == 0 and 0 or 1) or -1 end
	for i = 1, math.min(#lp, #rp) do
		local result = compareIdentifiers(lp[i], rp[i])
		if result ~= 0 then return result end
	end
	return order(#lp, #rp)
end

function Semver.normalize(text)
	local version = Semver.parse(text)
	if not version then return nil end
	local result = string.format("%d.%d.%d", version.major, version.minor, version.patch)
	if #version.prerelease > 0 then result = result .. "-" .. table.concat(version.prerelease, ".") end
	if #version.build > 0 then result = result .. "+" .. table.concat(version.build, ".") end
	return result
end

return Semver
