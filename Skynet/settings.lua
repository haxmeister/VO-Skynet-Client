-- Persistent client settings using VO's gkini store. Store the endpoint
-- together in one versioned value, so host and port cannot become mixed.
return function(read, write)
    local section, key, auto_key = "skynet", "server_v1", "auto_connect_v1"
    local default_host, default_port = "127.0.0.1", 6736
    local host, port = default_host, default_port
    local server_valid, auto_connect = true, false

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
        server_valid = false
    elseif saved ~= "" then
        local h, p = string.match(saved, "^([^:]+):(%d+)$")
        p = valid_port(p)
        if valid_host(h) and p then
            host, port = h, p
        else
            warning = "Invalid saved server settings; using defaults"
            server_valid = false
        end
    end

    -- Missing, invalid, or unreadable preferences never opt the player in.
    local auto_ok, auto_saved = pcall(read, section, auto_key, "0")
    local auto_warning
    if not auto_ok or (auto_saved ~= "0" and auto_saved ~= "1") then
        auto_warning = "Invalid or unreadable automatic connection setting; using off"
    else
        auto_connect = auto_saved == "1"
    end

    local function save(name, value, description)
        local written, result = pcall(write, section, name, value)
        if not written or result == false then return nil, "Could not save " .. description end
        local verified, stored = pcall(read, section, name, "")
        if not verified or stored ~= value then return nil, "Could not verify saved " .. description end
        return true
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
        local ok, err = save(key, packed, "server settings")
        if not ok then return nil, err end
        host, port, server_valid = new_host, new_port, true
        return true
    end

    function settings.ResetServer()
        return settings.SetServer(default_host, default_port)
    end

    function settings.GetAutoConnect()
        return auto_connect
    end

    function settings.SetAutoConnect(enabled)
        if type(enabled) ~= "boolean" then return nil, "Automatic connection must be on or off" end
        local ok, err = save(auto_key, enabled and "1" or "0", "automatic connection setting")
        if not ok then return nil, err end
        auto_connect = enabled
        return true
    end

    -- Do not silently connect to the fallback address if stored server
    -- settings were unreadable or invalid. Manual connection is allowed.
    function settings.CanAutoConnect()
        return auto_connect and server_valid
    end

    return settings, warning, auto_warning
end
