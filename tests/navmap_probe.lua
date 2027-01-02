-- Read-only map investigation and an explicitly requested, temporary
-- color test on a single selected map item.
local probe = {}
local native = dofile("Skynet/native_navmap.lua")
local get, locate, visibility, attribute = native.Get, native.Locate, native.Visibility, native.Attribute
local function id(value)
    if type(value) == "string" and #value <= 32 then
        local digits = value:match("^%s*(%d+)%s*$")
        if digits and #digits <= 10 then value = tonumber(digits) end
    end
    if type(value) == "number" and value >= 1 and value <= 2147483647
        and value == math.floor(value) then return value end
end

function probe.Run(emit)
    local function line(text) emit("Navmap probe: " .. text) end
    local map, reason = locate(true)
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

-- Compare the shared, native notes record with the current widget.
-- This is read-only: do not load/save notes or print free-form text.
function probe.Notes(emit, explicit_id)
    local sector = id(explicit_id)
    if not sector or sector > 8448 then return nil, "Use a sector ID from 1 to 8448" end
    local system = math.floor((sector - 1) / 256) + 1
    local function line(value) emit("Map notes: " .. value) end
    local function scalar(value, color)
        local kind = type(value)
        if kind == "string" then
            if color and #value <= 32 and (value:match("^%d+%s+%d+%s+%d+$")
                or value:match("^#?%x%x%x%x%x%x$")) then return value end
            return "string (" .. #value .. " bytes)"
        elseif color and kind == "number" and value >= 0 and value <= 16777215
            and value == math.floor(value) then return tostring(value) end
        return kind
    end
    local function key_name(key)
        if type(key) == "number" and id(key) then return string.format("%.0f", key) end
        if type(key) == "string" and #key <= 32 and key:match("^[%w_]+$") then return key end
    end
    local function color_field(key)
        local name = string.lower(key)
        return name:find("color", 1, true) or name:find("colour", 1, true)
            or name == "rgb" or name == "r" or name == "g" or name == "b"
    end
    local function selected(t, key)
        if type(t) ~= "table" then return nil end
        return get(function() return t[key] end) or get(function() return t[tostring(key)] end)
    end
    local function record(label, value, color)
        line(label .. ": " .. scalar(value, color))
        if type(value) ~= "table" then return end
        local list, n = {}, 0
        for key, child in pairs(value) do
            n = n + 1
            if n > 24 then break end
            local name = key_name(key)
            if name then list[#list+1] = name .. "=" .. scalar(child, color or color_field(name)) end
        end
        table.sort(list)
        if #list > 0 then line(label .. " fields: " .. table.concat(list, ", ")) end
    end
    line("System " .. system .. "; sector " .. sector)
    local notes = get(function() return SystemNotes end)
    line("SystemNotes: " .. type(notes))
    if type(notes) == "table" then
        local keys, count = {}, 0
        for key in pairs(notes) do
            count = count + 1
            if count > 24 then break end
            local name = key_name(key)
            if name then keys[#keys+1] = name end
        end
        table.sort(keys)
        line("SystemNotes keys: " .. (#keys > 0 and table.concat(keys, ", ") or "none"))
        local direct = selected(notes, sector)
        if direct ~= nil then record("SystemNotes[" .. sector .. "]", direct, false) end
    end
    for _, system_key in ipairs({system, system-1}) do
        local entry = selected(notes, system_key)
        local label = "SystemNotes[" .. system_key .. "]"
        if system_key == system or entry ~= nil then
            line(label .. ": " .. type(entry))
            if type(entry) == "table" then
                record(label .. "[" .. sector .. "]", selected(entry, sector), false)
                local n, fields = 0, 0
                for key, child in pairs(entry) do
                    n = n + 1
                    if n > 300 then line("System fields limited to 300 entries"); break end
                    if type(key) == "string" and key:match("^[%a_][%w_]*$") and #key <= 32 then
                        fields = fields + 1
                        if fields > 12 then line("Named system fields limited to 12"); break end
                        local name = label .. "." .. key
                        line(name .. ": " .. scalar(child, color_field(key)))
                        if type(child) == "table" then
                            record(name .. "[" .. sector .. "]", selected(child, sector), color_field(key))
                        end
                    end
                end
            end
        end
    end
    local map = locate(true)
    if map then
        local key = "COLOR" .. sector
        local ok, value = attribute(map.widget, key)
        line(map.layout .. " PDA " .. key .. ": " .. (ok and scalar(value, true) or "unavailable"))
    else
        line("No current navigation widget")
    end
    line("PDA roots: ship=" .. type(get(function() return PDAShipNavigationTab end))
        .. ", station=" .. type(get(function() return StationPDAShipNavigationTab end))
        .. ", capship=" .. type(get(function() return CapShipPDAShipNavigationTab end)))
    return true
end

-- One brief manual color test. Magenta is only a diagnostic, not a
-- proposed intelligence color. Nothing is written to settings or notes.
local active, shared_active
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
    if active or shared_active then return nil, "Clear the active test color first" end
    local map, reason = locate(true)
    if not map then return nil, reason end
    local w = map.widget
    if not native.Visible(map) then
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

-- Test the live shared model confirmed by the native note editor.
-- Copy only an existing native numeric color to a blank sector. Never
-- create note text or a new system/color table, and never call SaveSystemNotes.
local function shared_colors(system)
    local notes = get(function() return SystemNotes end)
    local entry = type(notes) == "table" and notes[system]
    local colors = type(entry) == "table" and entry.colors
    if type(colors) == "table" then return colors, entry end
end

function probe.ClearShared()
    local record = shared_active
    if not record then return true, "No active shared color test" end
    local timer = record.timer
    record.timer = nil
    if timer then pcall(function() timer:Kill() end) end
    -- Ordinary Lua tables are safe to access if the interface rebuilds.
    -- Clear our original entry only; do not edit a replacement table.
    local colors, entry = shared_colors(record.system)
    if record.colors[record.target] == record.value then
        if record.entry[record.target] ~= nil or record.entry[tostring(record.target)] ~= nil then
            shared_active = nil
            return nil, "A native note was added during the test; check that sector manually"
        end
        record.colors[record.target] = nil
        if record.colors[record.target] ~= nil then
            return nil, "Shared test color could not be cleared; check that sector manually"
        end
    elseif record.colors[record.target] ~= nil then
        shared_active = nil
        return true, "Shared test color changed independently; left unchanged"
    end
    shared_active = nil
    if colors ~= record.colors and colors and colors[record.target] ~= nil then
        return nil, "Notes table changed during test; check the new sector color manually"
    end
    return true, "Shared test color cleared: " .. record.target
end

function probe.PaintShared(make_timer, notify, target_id, source_id)
    if active or shared_active then return nil, "Clear the active test color first" end
    local target, source = id(target_id), id(source_id)
    if not target or not source or target > 8448 or source > 8448 or source == target then
        local function display(parsed, raw)
            if parsed then return tostring(parsed) end
            return "invalid " .. type(raw)
        end
        return nil, "Choose two different sector IDs from 1 to 8448 (target="
            .. display(target, target_id) .. ", source=" .. display(source, source_id) .. ")"
    end
    local system = math.floor((target - 1) / 256) + 1
    if math.floor((source - 1) / 256) + 1 ~= system then
        return nil, "Test sectors must be in the same system"
    end
    local colors, entry = shared_colors(system)
    if not colors then return nil, "No shared native color table for that system" end
    local value = colors[source]
    if type(value) ~= "number" or value < 0 or value > 16777215 or value ~= math.floor(value) then
        return nil, "Source sector needs an existing native numeric color"
    end
    if colors[target] ~= nil or colors[tostring(target)] ~= nil
        or entry[target] ~= nil or entry[tostring(target)] ~= nil then
        return nil, "Target already has a native note or color; choose a blank sector"
    end
    local made, timer = pcall(make_timer)
    if not made or not timer then return nil, "Could not create shared test cleanup timer" end
    local record = {colors = colors, entry = entry, system = system, target = target, value = value, timer = timer}
    shared_active = record
    local armed, result = pcall(function()
        return timer:SetTimeout(30000, function()
            if shared_active ~= record then return end
            record.timer = nil
            local ran, ok, message = pcall(probe.ClearShared)
            if ran then notify(ok, message)
            else notify(false, "Shared test color cleanup failed; check that sector manually") end
        end)
    end)
    if not armed or result == false or shared_active ~= record then
        if shared_active == record then shared_active = nil end
        pcall(function() timer:Kill() end)
        return nil, "Could not arm shared test cleanup timer"
    end
    -- Revalidate the shared table after arming cleanup.
    local current, now = shared_colors(system)
    if current ~= colors or now ~= entry or colors[target] ~= nil or colors[tostring(target)] ~= nil
        or entry[target] ~= nil or entry[tostring(target)] ~= nil or colors[source] ~= value then
        shared_active = nil
        pcall(function() timer:Kill() end)
        return nil, "Shared notes changed before the test"
    end
    local wrote = pcall(function() colors[target] = value end)
    if not wrote or colors[target] ~= value then
        local cleared, message = probe.ClearShared()
        return nil, cleared and "Shared color write not confirmed" or message
    end
    return true, "Temporary shared color: SystemNotes[" .. system .. "].colors[" .. target .. "]="
        .. value .. "; clears after 30 seconds"
end

return probe
