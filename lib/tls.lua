-- TLS hostname checking for LuaSec: verify SAN dNSName entries (exact or one-label wildcard).
local Tls = {}

Tls.SAN_OID = "2.5.29.17"
Tls.DEFAULT_OPTIONS = { "all", "no_sslv2", "no_sslv3", "no_tlsv1" }
Tls.TIMEOUT = 60

function Tls.options(ca_file)
	local options = { verify = "peer", cafile = ca_file }
	options.create = Tls.create(options)
	return options
end

function Tls.matches(pattern, host)
	if type(pattern) ~= "string" or type(host) ~= "string" or pattern == "" or host == "" then return false end
	pattern = pattern:lower():gsub("%.$", "")
	host = host:lower():gsub("%.$", "")
	if pattern == host then return true end
	local suffix = pattern:match("^%*%.(.+)$")
	if not suffix or suffix:find("*", 1, true) or not suffix:find(".", 1, true) then return false end
	return host:match("^[^.]+%.(.+)$") == suffix
end

function Tls.certificateMatches(cert, host)
	if not cert or not cert.extensions then return false, "no certificate" end
	local ok, extensions = pcall(cert.extensions, cert)
	local names = ok and type(extensions) == "table" and type(extensions[Tls.SAN_OID]) == "table"
		and extensions[Tls.SAN_OID].dNSName or nil
	if type(names) ~= "table" or #names == 0 then return false, "certificate has no DNS names" end
	for __, name in ipairs(names) do
		if Tls.matches(name, host) then return true end
	end
	return false, "certificate is not valid for " .. tostring(host)
end

local function closeWith(sock, err)
	sock:close()
	return nil, err
end

function Tls.create(params, deps)
	deps = deps or {}
	local settings = {
		mode = "client",
		protocol = params.protocol or "any",
		verify = params.verify or "peer",
		options = params.options or Tls.DEFAULT_OPTIONS,
		cafile = params.cafile,
		capath = params.capath,
	}
	return function()
		local socket = deps.socket or require("socket")
		local ssl = deps.ssl or require("ssl")
		local tcp, tcp_err = socket.tcp()
		if not tcp then return nil, tcp_err end
		local conn = { sock = tcp }
		function conn:settimeout()
			return self.sock:settimeout(Tls.TIMEOUT)
		end
		function conn:connect(host, port)
			local connected, connect_err = self.sock:connect(host, port)
			if not connected then return nil, connect_err end
			local wrapped, wrap_err = ssl.wrap(self.sock, settings)
			if not wrapped then return closeWith(self.sock, wrap_err) end
			self.sock = wrapped
			wrapped:sni(host)
			wrapped:settimeout(Tls.TIMEOUT)
			local shaken, shake_err = wrapped:dohandshake()
			if not shaken then return closeWith(wrapped, shake_err) end
			local valid, why = Tls.certificateMatches(wrapped:getpeercertificate(), host)
			if not valid then return closeWith(wrapped, "certificate verify failed: " .. why) end
			for name, method in pairs(getmetatable(wrapped).__index) do
				if type(method) == "function" and name ~= "connect" and name ~= "settimeout" then
					self[name] = function(me, ...)
						return method(me.sock, ...)
					end
				end
			end
			return 1
		end
		function conn:close()
			return self.sock:close()
		end
		return conn
	end
end

return Tls
