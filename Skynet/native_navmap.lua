-- Native PDA navmap access, shared by the diagnostic and adapter.
-- Retain only a station child-index path, never a native handle.
local function get(fn)
    local ok, value = pcall(fn)
    if ok then return value end
end
local function kind(api, w)
    if type(w) == "userdata" then return get(function() return api.GetType(w) end) end
end
local function visibility(handle)
    local value = get(function() return handle.visible end)
    return value == "YES" and "visible" or value == "NO" and "hidden" or "unknown"
end

-- The navmap and its tab can retain local VISIBLE=YES while a
-- containing PDA page or dialog is closed.
local function visible(map)
    if visibility(map.root) ~= "visible" or visibility(map.widget) ~= "visible" then return false end
    local w = map.widget
    for _ = 1, 32 do
        if visibility(w) == "hidden" then return false end
        if w == map.root then
            -- Continue above the ship tab; the station root is already
            -- the current station dialog.
            if kind(map.api, w) == "dialog" then return true end
        end
        local ok, parent = pcall(map.api.GetParent, w)
        if not ok or type(parent) ~= "userdata" then return true end
        if parent == w then return false end
        w = parent
    end
    return false
end

local function child(api, w, index)
    local c = get(function() return w[index] end)
    if kind(api, c) and get(function() return api.GetParent(c) end) == w then return c end
end

-- Resolve the exact ship navigation chain verified in flight.
local function ship_map(api)
    local root = get(function() return PDAShipNavigationTab end)
    if kind(api, root) ~= "hbox" then return nil, "Navigation tab unavailable" end
    local w, path = root, "PDAShipNavigationTab"
    for _, expected in ipairs({"frame", "hbox", "zbox", "navmap"}) do
        local c = child(api, w, 1)
        path = path .. "[1]"
        if kind(api, c) ~= expected then
            return nil, "Layout differs at " .. path .. " (expected " .. expected .. ")"
        end
        w = c
    end
    return {api = api, root = root, widget = w, path = path, layout = "ship"}
end

-- A docked client has a separate PDA. Anchor the search in the
-- visible station dialog reached through its known chat area.
local station_path, station_wait = nil, 0
local function station_map(api, force_search)
    local chat = get(function() return StationChatArea end)
    if not kind(api, chat) then station_wait = 0; return end
    local root = chat
    for _ = 1, 16 do
        if visibility(root) == "hidden" then station_wait = 0; return end
        if kind(api, root) == "dialog" then break end
        local p = get(function() return api.GetParent(root) end)
        if not kind(api, p) or p == root then return end
        root = p
    end
    if kind(api, root) ~= "dialog" or visibility(root) ~= "visible" then station_wait = 0; return end
    local function result(w, indices)
        local path = "Station dialog"
        for _, i in ipairs(indices) do path = path .. "[" .. tostring(i) .. "]" end
        return {api = api, root = root, widget = w, path = path, layout = "station"}
    end
    if station_path then
        local w = root
        for _, i in ipairs(station_path) do
            w = child(api, w, i)
            if not w then break end
        end
        if kind(api, w) == "navmap" then
            -- Return the same verified map even when its page is hidden,
            -- so the adapter can safely remove colors without searching.
            return result(w, station_path)
        end
        station_path, station_wait = nil, 0
    end
    -- When a different station page is open, avoid repeatedly walking
    -- the full dialog on each 500ms poll. A manual refresh bypasses this.
    if station_wait > 0 and not force_search then
        station_wait = station_wait - 1
        return
    end

    -- On the first open (or after a layout change) discover one visible
    -- native navmap. Bound both depth and size, and refuse ambiguity or
    -- incomplete searches rather than guessing at a different widget.
    local seen, count, found, limited, ambiguous = {}, 0, nil, false, false
    local function walk(w, path, depth)
        if w == chat or seen[w] or visibility(w) == "hidden" then return end
        if count >= 256 or depth > 16 then limited = true; return end
        count, seen[w] = count+1, true
        if kind(api, w) == "navmap" then
            local candidate = result(w, path)
            if visible(candidate) then
                if found then ambiguous = true; return end
                found = {map = candidate, indices = path}
            end
            return
        end
        for i = 1, 32 do
            if limited or ambiguous then return end
            local c = child(api, w, i)
            if not c then break end
            local next_path = {}
            for j, index in ipairs(path) do next_path[j] = index end
            next_path[#next_path+1] = i
            walk(c, next_path, depth+1)
            if i == 32 and child(api, w, 33) then limited = true; return end
        end
    end
    walk(root, {}, 0)
    if found and not limited and not ambiguous then
        station_path, station_wait = found.indices, 0
        return found.map
    end
    station_wait = 3
end

local function locate(force_search)
    local api = get(function() return iup end)
    if type(api) ~= "table" or type(get(function() return api.GetType end)) ~= "function"
        or type(get(function() return api.GetParent end)) ~= "function" then
        return nil, "IUP inspection unavailable"
    end
    -- Station first only when the known station dialog is visible.
    local station = station_map(api, force_search)
    if station then return station end
    return ship_map(api)
end
local function attribute(w, name)
    local ok, value = pcall(function() return w[name] end)
    if ok and value ~= nil then return true, value end
    local lower_ok, lower_value = pcall(function() return w[string.lower(name)] end)
    if lower_ok and lower_value ~= nil then return true, lower_value end
    return ok or lower_ok, nil
end
return {
    Get = get,
    Locate = locate,
    Visibility = visibility,
    Visible = visible,
    Attribute = attribute,
}
