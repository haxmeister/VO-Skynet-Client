-- The flight probe found this native navigation-map layout in VO.
-- Read only the currently exposed handle and its attribute names.
return function(emit)
    local function get(fn)
        local ok, value = pcall(fn)
        if ok then return value end
    end
    local function line(text) emit("Navmap probe: " .. text) end
    local api = get(function() return iup end)
    if type(api) ~= "table" or type(get(function() return api.GetType end)) ~= "function"
        or type(get(function() return api.GetParent end)) ~= "function" then
        line("IUP inspection unavailable"); return
    end
    local function kind(w)
        if type(w) == "userdata" then return get(function() return api.GetType(w) end) end
    end
    local root = get(function() return PDAShipNavigationTab end)
    if kind(root) ~= "hbox" then line("Navigation tab unavailable"); return end
    local w, path = root, "PDAShipNavigationTab"
    for _, expected in ipairs({"frame", "hbox", "zbox", "navmap"}) do
        local child = get(function() return w[1] end)
        path = path .. "[1]"
        if kind(child) ~= expected or get(function() return api.GetParent(child) end) ~= w then
            line("Layout differs at " .. path .. " (expected " .. expected .. ")")
            return
        end
        w = child
    end
    line(path .. " = navmap")
    local function visibility(handle)
        local value = get(function() return handle.visible end)
        return value == "YES" and "visible" or value == "NO" and "hidden" or "unknown"
    end
    line("Tab: " .. visibility(root) .. "; map: " .. visibility(w))

    -- VO's IUP adapter has exposed GetAttributes on other native widgets.
    -- Its return representation may differ across versions. Never print
    -- the raw attribute string or arbitrary attribute values.
    local attrs = get(function() return api.GetAttributes(w) end)
    line("GetAttributes: " .. type(attrs))
    local names, seen = {}, {}
    local function add(name)
        if #names >= 80 or type(name) ~= "string" or #name > 64
            or not name:match("^[%a_][%w_]*$") or seen[name] then return end
        seen[name], names[#names+1] = true, name
    end
    if type(attrs) == "table" then
        local n = 0
        for key, value in pairs(attrs) do
            n = n + 1
            if n > 128 then break end
            if type(key) == "string" then add(key)
            elseif type(key) == "number" then add(value) end
        end
    elseif type(attrs) == "string" then
        -- IUP attribute strings are comma-separated assignments, with
        -- quoted values. Take only the leading key from each assignment.
        local s = attrs:sub(1, 16384)
        local start, quote, escaped = 1, false, false
        local function field(last)
            local entry = s:sub(start, last)
            add(entry:match("^%s*([%a_][%w_]*)%s*="))
        end
        for i = 1, #s do
            local ch = s:sub(i,i)
            if quote then
                if escaped then escaped = false
                elseif ch == "\\" then escaped = true
                elseif ch == '"' then quote = false end
            elseif ch == '"' then quote = true
            elseif ch == "," or ch == "\n" then
                field(i-1)
                start = i+1
            end
        end
        if not quote then field(#s) end
    end
    table.sort(names)
    for i = 1, #names, 6 do
        line("Attributes: " .. table.concat(names, ", ", i, math.min(i+5, #names)))
    end
    if #names == 0 then line("No attribute names returned") end

    -- Both live maps exposed CURRENTID and CLICKEDID. They may be
    -- numeric strings and their meaning can differ by map view. Do
    -- not read NAVMAP_DATA: its representation and ownership are unknown.
    local function attribute(name)
        local ok, value = pcall(function() return w[name] end)
        if ok and value ~= nil then return true, value end
        local lower_ok, lower_value = pcall(function() return w[string.lower(name)] end)
        if lower_ok and lower_value ~= nil then return true, lower_value end
        return ok or lower_ok, nil
    end
    local function id(value)
        if type(value) == "string" and #value <= 10 and value:match("^%d+$") then
            value = tonumber(value)
        end
        if type(value) == "number" and value >= 1 and value <= 2147483647
            and value == math.floor(value) then return value end
    end
    local function display_id(ok, value)
        if not ok then return "unavailable" end
        if value == nil then return "nil" end
        if type(value) == "number" and value == math.floor(value) and math.abs(value) <= 2147483647 then
            return tostring(value)
        end
        if type(value) == "string" and #value <= 11 and value:match("^%-?%d+$") then return value end
        return type(value)
    end
    local current_ok, current = attribute("CURRENTID")
    local clicked_ok, clicked = attribute("CLICKEDID")
    line("CURRENTID=" .. display_id(current_ok, current)
        .. "; CLICKEDID=" .. display_id(clicked_ok, clicked))
    local sector_ok, current_sector = pcall(function() return GetCurrentSectorid() end)
    line("Game sector ID=" .. display_id(sector_ok, current_sector))
    local colors = {}
    local function color(label, value)
        local number = id(value)
        if not number then return end
        local key = "COLOR" .. string.format("%.0f", number)
        if colors[key] then return end
        colors[key] = true
        local ok, stored = attribute(key)
        local display
        if not ok then display = "unavailable"
        elseif type(stored) == "string" and #stored <= 32
            and stored:match("^%d+%s+%d+%s+%d+$") then display = stored
        else display = type(stored) end
        line(key .. " (" .. label .. "): " .. display)
    end
    -- The historical VO navmap supported COLOR<sector ID>. Query
    -- one actual sector and, when different, the clicked map item.
    -- A nil result can mean the map has no explicit color override.
    if sector_ok then color("game sector", current_sector) end
    if clicked_ok then color("clicked item", clicked) end

    -- These are research leads, not claimed map APIs. Display only
    -- numeric and recognized enum values; do not call any methods.
    local enums = {YES=true, NO=true, ON=true, OFF=true,
        SYSTEM=true, UNIVERSE=true, SECTOR=true, GALAXY=true}
    local fields = {}
    for _, name in ipairs({"maptype", "mapmode", "mode", "systemid", "sectorid",
        "selectedsystem", "selectedsector", "selected", "value", "zoom", "showsystem",
        "showuniverse", "currentsector", "currentsystem"}) do
        local v = get(function() return w[name] end)
        if v ~= nil then
            local display = type(v)
            if type(v) == "number" or type(v) == "boolean" then display = tostring(v)
            elseif type(v) == "string" and #v <= 24
                and (enums[string.upper(v)] or v:match("^%-?%d+$")) then display = v end
            fields[#fields+1] = name .. "=" .. display
        end
    end
    if #fields == 0 then line("No known map-mode or selection fields found") end
    for i = 1, #fields, 4 do
        line("Map fields: " .. table.concat(fields, ", ", i, math.min(i+3, #fields)))
    end
    local notes = get(function() return SystemNotes end)
    if type(notes) == "table" then
        local count = 0
        for _ in pairs(notes) do count = count+1; if count >= 64 then break end end
        line("SystemNotes: " .. tostring(count) .. (count == 64 and "+" or "") .. " entries")
    else
        line("SystemNotes: " .. type(notes))
    end
end
