-- Native ship PDA navmap access. The verified layout is shared by the
-- diagnostic and the live presence adapter. No native handles are retained.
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
return {
    Get = get,
    Locate = locate,
    Visibility = visibility,
    Attribute = attribute,
}
