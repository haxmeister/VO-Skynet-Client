-- Read-only map investigation and an explicitly requested, temporary
-- color test on a single selected map item.
local probe = {}
local function get(fn)
    local ok, value = pcall(fn)
    if ok then return value end
end

-- Resolve only the verified current widget chain. Never access saved
-- native handles before proving they still belong to this interface.
local function locate()
    local api = get(function() return iup end)
    if type(api) ~= "table" or type(get(function() return api.GetType end)) ~= "function"
        or type(get(function() return api.GetParent end)) ~= "function" then
        return nil, "IUP inspection unavailable"
    end
    local function kind(w)
        if type(w) == "userdata" then return get(function() return api.GetType(w) end) end
    end
    local root = get(function() return PDAShipNavigationTab end)
    if kind(root) ~= "hbox" then return nil, "Navigation tab unavailable" end
    local w, path = root, "PDAShipNavigationTab"
    for _, expected in ipairs({"frame", "hbox", "zbox", "navmap"}) do
        local child = get(function() return w[1] end)
        path = path .. "[1]"
        if kind(child) ~= expected or get(function() return api.GetParent(child) end) ~= w then
            return nil, "Layout differs at " .. path .. " (expected " .. expected .. ")"
        end
        w = child
    end
    return {api = api, root = root, widget = w, path = path}
end
local function visibility(handle)
    local value = get(function() return handle.visible end)
    return value == "YES" and "visible" or value == "NO" and "hidden" or "unknown"
end
local function attribute(w, name)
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

function probe.Run(emit)
    local function line(text) emit("Navmap probe: " .. text) end
    local map, reason = locate()
    if not map then line(reason); return end
    local api, root, w = map.api, map.root, map.widget
    line(map.path .. " = navmap")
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
    local function display_id(ok, value)
        if not ok then return "unavailable" end
        if value == nil then return "nil" end
        if type(value) == "number" and value == math.floor(value) and math.abs(value) <= 2147483647 then
            return tostring(value)
        end
        if type(value) == "string" and #value <= 11 and value:match("^%-?%d+$") then return value end
        return type(value)
    end
    local current_ok, current = attribute(w, "CURRENTID")
    local clicked_ok, clicked = attribute(w, "CLICKEDID")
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
        local ok, stored = attribute(w, key)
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

-- One brief manual color test. Magenta is only a diagnostic, not a
-- proposed intelligence color. Nothing is written to settings or notes.
local active
local test_color = "255 0 255"

local function owns_color(value)
    return type(value) == "string" and value:match("^%s*255%s+0%s+255%s*$") ~= nil
end

function probe.Clear()
    local record = active
    if not record then return true, "No active test color" end
    active = nil
    local timer = record.timer
    record.timer = nil
    if timer then pcall(function() timer:Kill() end) end
    local map = locate()
    if not map or map.widget ~= record.widget or map.root ~= record.root then
        return true, "Map changed; test handle discarded"
    end
    local w = map.widget
    local read, value = attribute(w, record.key)
    if not read then
        active = record
        return nil, "Could not read test color; reload the interface"
    end
    if value ~= nil and not owns_color(value) then
        return true, "Map color changed independently; left unchanged"
    end
    -- The test never overwrites an existing readable color. A nil value
    -- is the observed initial state, so resetting to nil is the first
    -- restoration test. We still need visual confirmation in VO.
    local ok = pcall(function() w[record.key] = nil end)
    local verified, after = attribute(w, record.key)
    if not ok or not verified or after ~= nil then
        active = record
        return nil, "Could not verify color reset; reload the interface"
    end
    return true, "Test color cleared: " .. record.key
end

function probe.Paint(make_timer, notify, explicit_id)
    if active then return nil, "Clear the active test color first" end
    local map, reason = locate()
    if not map then return nil, reason end
    local w = map.widget
    if visibility(map.root) ~= "visible" or visibility(w) ~= "visible" then
        return nil, "Open the system map first"
    end
    local sector
    if explicit_id ~= nil then
        sector = id(explicit_id)
        if not sector or sector > 8448 then return nil, "Use a sector ID from 1 to 8448" end
    else
        local read, clicked = attribute(w, "CLICKEDID")
        sector = read and id(clicked)
        -- CLICKEDID can be stale even when the system map is visible.
        -- The first 32 items are also ambiguous with universe-map IDs.
        if not sector or sector <= 32 or sector > 8448 then
            return nil, "Select a sector on the system map first (ID over 32), or give its ID"
        end
    end
    local key = "COLOR" .. string.format("%.0f", sector)
    local old_ok, old = attribute(w, key)
    if not old_ok or old ~= nil then
        return nil, "Selected sector already has a color or cannot be read; choose another sector"
    end
    local made, timer = pcall(make_timer)
    if not made or not timer then return nil, "Could not create test cleanup timer" end
    local record = {root = map.root, widget = w, key = key, timer = timer}
    active = record
    local armed, result = pcall(function()
        return timer:SetTimeout(30000, function()
            if active ~= record then return end
            record.timer = nil
            local ok, message = probe.Clear()
            notify(ok, message)
        end)
    end)
    if not armed or result == false or active ~= record then
        if active == record then active = nil end
        pcall(function() timer:Kill() end)
        return nil, "Could not arm test cleanup timer"
    end
    -- Revalidate the live map before modifying it.
    local now = locate()
    if not now or now.root ~= map.root or now.widget ~= w then
        active = nil
        pcall(function() timer:Kill() end)
        return nil, "Map changed before test"
    end
    local before_ok, before = attribute(w, key)
    if not before_ok or before ~= nil then
        active = nil
        pcall(function() timer:Kill() end)
        return nil, "Selected sector color changed before test"
    end
    local written = pcall(function() w[key] = test_color end)
    local verified, value = attribute(w, key)
    if not written or not verified or (value ~= nil and not owns_color(value)) then
        local cleared, message = probe.Clear()
        return nil, cleared and "Color write not confirmed: " .. key or message
    end
    -- The COLOR attribute may be write-only; the screenshot is the
    -- evidence of actual drawing, even if the assignment returned.
    return true, "Temporary magenta test: " .. key
        .. (explicit_id ~= nil and " (explicit ID)" or " (clicked ID)")
        .. (value == nil and " (readback nil; check map)" or " (readback confirmed)")
        .. "; clears after 30 seconds"
end

return probe
