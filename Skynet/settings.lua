-- Persistent client settings using VO's gkini store. Store the endpoint
-- together in one versioned value, so host and port cannot become mixed.
return function(read, write)
    local section, key = "skynet", "server_v1"
    local default_host, default_port = "127.0.0.1", 6736
    local host, port = default_host, default_port

    local function valid_host(value)
        if type(value) ~= "string" or #value == 0 or #value > 253 then return false end
        -- Native TCP accepts a host name or an IP address. For now only
        -- IPv4 and DNS names are supported; IPv6 needs a live VO test.
        if string.find(value, "[^A-Za-z0-9.%-]") then return false end
        if string.match(value, "^[0-9.]+$") then
            local a, b, c, d = string.match(value, "^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
            if not a then return false end
            for _, part in pairs({a, b, c, d}) do
                if #part > 3 or (#part > 1 and part:sub(1,1) == "0")
                    or tonumber(part) > 255 then return false end
            end
            return true
        end
        local name = value
        if name:sub(-1) == "." then name = name:sub(1,-2) end
        if name == "" or name:sub(1,1) == "." or name:sub(-1) == "."
            or string.find(name, "..", 1, true) then return false end
        for label in string.gmatch(name, "[^.]+") do
            if #label > 63 or label:sub(1,1) == "-" or label:sub(-1) == "-" then
                return false
            end
        end
        return true
    end

    local function valid_port(value)
        if type(value) == "string" then
            if not string.match(value, "^%d+$") or #value > 5 then return nil end
            value = tonumber(value)
        end
        if type(value) ~= "number" or not (value >= 1 and value <= 65535)
            or value ~= math.floor(value) then return nil end
        return value
    end

    local ok, saved = pcall(read, section, key, "")
    local warning
    if not ok or type(saved) ~= "string" then
        warning = "Could not read saved server settings; using defaults"
    elseif saved ~= "" then
        local h, p = string.match(saved, "^([^:]+):(%d+)$")
        p = valid_port(p)
        if valid_host(h) and p then
            host, port = h, p
        else
            warning = "Invalid saved server settings; using defaults"
        end
    end

    local settings = {}
    function settings.GetServer()
        return {host = host, port = port}
    end

    function settings.SetServer(new_host, new_port)
        if not valid_host(new_host) then return nil, "Enter a valid IPv4 address or host name" end
        new_port = valid_port(new_port)
        if not new_port then return nil, "Port must be an integer from 1 to 65535" end
        local packed = new_host .. ":" .. tostring(new_port)
        local written, result = pcall(write, section, key, packed)
        if not written or result == false then return nil, "Could not save server settings" end
        -- WriteString normally returns nil. Check that VO's store now
        -- contains the requested value before changing the live settings.
        local verified, value = pcall(read, section, key, "")
        if not verified or value ~= packed then return nil, "Could not verify saved server settings" end
        host, port = new_host, new_port
        return true
    end

    function settings.ResetServer()
        return settings.SetServer(default_host, default_port)
    end

    return settings, warning
end
