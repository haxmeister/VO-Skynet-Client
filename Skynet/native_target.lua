-- Optional native flight HUD adapter. Only create and change our own group.
-- The researched VO HUD exposes original children through numeric indexing;
-- appended IUP children need not appear there. Verify actual native parents.
return function(in_game)
    local adapter = {}
    -- VO may replace a HUD within an interface session. Keep a small
    -- registry so a returning panel cannot receive a duplicate row.
    -- Never dereference non-current native handles. If repeated rebuilds
    -- exhaust this bound, use the chat fallback until interface reload.
    local records, max_records = {}, 8
    local amber = "255 180 85"
    local colors = {
        ally = "116 222 134", kos = "255 98 98",
        neutral = "195 213 220", protected = amber,
    }

    local standing_names = {ally = "Ally", kos = "KOS", neutral = "Neutral", protected = "Protected"}

    local function get(fn)
        local ok, value = pcall(fn)
        if ok then return value end
    end

    local function call(fn, ...)
        local ok, result = pcall(fn, ...)
        return ok and result ~= false, result
    end

    local function capabilities()
        local api = get(function() return iup end)
        if not api then return end
        for _, name in pairs({"GetType", "GetParent", "label", "vbox", "Append",
            "Map", "Refresh", "Detach", "Destroy"}) do
            if type(get(function() return api[name] end)) ~= "function" then return end
        end
        return api
    end

    local function kind(api, w, expected)
        return type(w) == "userdata"
            and get(function() return api.GetType(w) end) == expected
    end

    local function parent(api, w, expected)
        if type(w) ~= "userdata" then return end
        local p = get(function() return api.GetParent(w) end)
        if kind(api, p, expected) then return p end
    end

    local function child(w, index)
        return get(function() return w[index] end)
    end

    local function locate(api)
        local hud = get(function() return HUD end)
        if type(hud) ~= "table" then return end
        local name = get(function() return hud.targetname end)
        if not kind(api, name, "label") then return end
        local row = parent(api, name, "hbox")
        local panel = row and parent(api, row, "vbox")
        local frame = panel and parent(api, panel, "frame")
        if not frame or child(frame, 1) ~= panel or child(panel, 1) ~= row
            or child(row, 2) ~= name then return end
        return {hud = hud, name = name, row = row, panel = panel, frame = frame, api = api}
    end

    local function layout(api)
        local r = locate(api)
        if not r then return end
        local hud = r.hud
        local ship = get(function() return hud.targetshiptype end)
        local nation = get(function() return hud.targetnation end)
        local distance = get(function() return hud.targetdistance end)
        local ping = get(function() return hud.targetpingstatus end)
        local health = get(function() return hud.targethealth end)
        for _, w in pairs({ship or false, nation or false, distance or false, ping or false}) do
            if not kind(api, w, "label") then return end
        end
        if not kind(api, health, "progressbar") then return end
        local sr, fr, dr = parent(api, ship, "hbox"), parent(api, nation, "hbox"), parent(api, distance, "hbox")
        local hb = parent(api, health, "zbox")
        local hr = hb and parent(api, hb, "hbox")
        if not sr or not fr or not dr or not hr then return end
        local rows = {r.row, hr, dr, fr, sr}
        for i = 1, 5 do
            if child(r.panel, i) ~= rows[i] or parent(api, rows[i], "vbox") ~= r.panel
                or not kind(api, child(rows[i], 1), "label") then return end
        end
        if child(sr, 2) ~= ship or child(fr, 2) ~= nation or child(dr, 2) ~= distance
            or child(dr, 3) ~= ping or child(hr, 2) ~= hb or child(hb, 1) ~= health then return end
        r.rows, r.ship = rows, ship
        return r
    end

    local function same(r, current)
        if not current or r.panel ~= current.panel or r.frame ~= current.frame then return false end
        for i = 1, 5 do if r.rows[i] ~= current.rows[i] then return false end end
        return true
    end

    local function members(r)
        if not kind(r.api, r.group, "vbox") then return false end
        for i = 1, 4 do
            local w = r.children[i]
            if child(r.group, i) ~= w or not kind(r.api, w, "label")
                or parent(r.api, w, "vbox") ~= r.group then return false end
        end
        return child(r.group, 5) == nil
    end

    local function live(r)
        -- Check current native anchors before trying any old group handle.
        local current = locate(r.api)
        return current and current.panel == r.panel and current.frame == r.frame
            and parent(r.api, r.group, "vbox") == r.panel
    end

    local function attached(r)
        if not same(r, layout(r.api)) then return false end
        local sixth = child(r.panel, 6)
        return (sixth == nil or sixth == r.group) and child(r.panel, 7) == nil
            and live(r) and members(r)
    end

    local function hide(r)
        if not live(r) then return false end
        local changed = false
        if get(function() return r.group.visible end) ~= "NO" then
            call(function() r.group.visible = "NO" end)
            changed = true
        end
        -- Clear private text in verified owned children even if hiding fails.
        if members(r) then
            for i = 3, 4 do
                local w = r.children[i]
                if get(function() return w.title end) ~= "" then
                    call(function() w.title = "" end)
                    changed = true
                end
            end
        end
        if changed then call(r.api.Refresh, r.panel) end
        if not live(r) or not members(r) then return false end
        return get(function() return r.group.visible end) == "NO"
            and get(function() return r.children[3].title end) == ""
            and get(function() return r.children[4].title end) == ""
    end

    local function find(current)
        if not current then return end
        for i = 1, #records do
            local r = records[i]
            if r.panel == current.panel and r.frame == current.frame then return r end
        end
    end

    local function forget(r)
        for i = 1, #records do
            if records[i] == r then table.remove(records, i); return end
        end
    end

    local function active()
        -- VO can destroy the native HUD before our UNLOAD_INTERFACE
        -- callback. The Lua HUD globals may still contain dead userdata.
        -- Do not even call GetType/GetParent after leaving the game.
        if not in_game() or #records == 0 then return end
        local api = capabilities()
        return api and find(locate(api))
    end

    function adapter.Hide()
        local r = active()
        if r then hide(r) end
    end

    local function remove(r)
        if not attached(r) then return false end
        if not call(r.api.Detach, r.group) then return false end
        local ok, p = pcall(r.api.GetParent, r.group)
        if not ok or p ~= nil or not same(r, layout(r.api)) or child(r.panel, 6) ~= nil
            or not members(r) then return false end
        if not call(r.api.Destroy, r.group) then return false end
        call(r.api.Refresh, r.panel)
        return true
    end

    function adapter.Stop()
        -- During shutdown VO owns destruction of its dialog tree.
        -- Drop our references without reading or editing any IUP handle.
        if not in_game() then records = {}; return end
        local r = active()
        if not r then return end
        hide(r)
        if remove(r) then forget(r) end
    end

    local function numeric_font(value)
        local n = (type(value) == "number" or type(value) == "string") and tonumber(value)
        if n and n > 0 and n < math.huge then return n end
    end

    local function fonts_match(r, n)
        for i = 1, 4 do
            local actual = numeric_font(get(function() return r.children[i].font end))
            if not actual or math.abs(actual - n) >= 0.01 then return false end
        end
        return true
    end

    local function create(r)
        if #records >= max_records or child(r.panel, 6) ~= nil then return end
        local font = get(function() return r.ship.font end)
        local n = numeric_font(font)
        if not n then return end
        -- Reserve the panel before using new constructors. If creation
        -- fails before ownership is established, keep a non-ready record
        -- and fall back to chat rather than repeatedly making partial groups.
        records[#records+1] = r
        -- Construct off the HUD. Start with no private data; preserve the
        -- native-font spacer and amber ASCII wordmark from the live probe.
        local children = {}
        local function discard_detached()
            for i = 1, #children do
                local child = children[i]
                local ok, p = pcall(r.api.GetParent, child)
                if ok and p == nil then call(r.api.Destroy, child) end
            end
        end
        local titles = {" ", "SKYNET", "", ""}
        for i = 1, 4 do
            local w = get(function()
                return r.api.label({title = titles[i], font = font, expand = "HORIZONTAL",
                    fgcolor = i == 2 and amber or colors.neutral})
            end)
            local ok, p
            if kind(r.api, w, "label") then ok, p = pcall(r.api.GetParent, w) end
            if not ok or p ~= nil then discard_detached(); return end
            for j = 1, #children do
                if children[j] == w then discard_detached(); return end
            end
            children[#children+1] = w
        end
        local w = get(function()
            return r.api.vbox({children[1], children[2], children[3], children[4],
                expand = "HORIZONTAL", gap = 0, margin = "0x0"})
        end)
        local ok, p
        if kind(r.api, w, "vbox") then ok, p = pcall(r.api.GetParent, w) end
        if not ok or p ~= nil then discard_detached(); return end
        r.group, r.children = w, children
        if not members(r) then discard_detached(); return end
        local appended = call(r.api.Append, r.panel, w)
        if not appended or not attached(r) then
            if attached(r) then
                hide(r)
                if remove(r) then forget(r) end
            else
                local read_ok, p = pcall(r.api.GetParent, w)
                if read_ok and p == nil and same(r, layout(r.api)) and child(r.panel, 6) == nil
                    and members(r) and call(r.api.Destroy, w) then forget(r) end
            end
            return
        end
        local mapped, result = call(r.api.Map, w)
        if not mapped or (type(result) == "number" and result ~= 0)
            or not attached(r) or not fonts_match(r, n) then
            hide(r)
            if remove(r) then forget(r) end
            return
        end
        r.font, r.ready = n, true
        return r
    end

    function adapter.Show(standing, warranty)
        if not in_game() or not colors[standing] or (standing == "protected"
            and (type(warranty) ~= "string" or warranty == "")) then
            adapter.Hide()
            return false
        end
        local api = capabilities()
        local current = api and layout(api)
        if not current then adapter.Hide(); return false end
        local r = find(current)
        if r and (not r.ready or not attached(r)) then adapter.Hide(); return false end
        if not r then r = create(current) end
        if not r then return false end
        local font = get(function() return current.ship.font end)
        local n = numeric_font(font)
        if not n then hide(r); return false end
        local status, countdown = r.children[3], r.children[4]
        local protected = standing == "protected"
        local title = "Standing: " .. standing_names[standing]
        local warranty_title = protected and "Warranty: " .. warranty or ""
        local warranty_visible = protected and "YES" or "NO"
        local changed = false
        local function set(w, key, value)
            if get(function() return w[key] end) == value then return true end
            if not call(function() w[key] = value end) then return false end
            changed = true
            return true
        end
        if r.font ~= n then
            for i = 1, 4 do
                if not set(r.children[i], "font", font) then hide(r); return false end
            end
            if not fonts_match(r, n) then hide(r); return false end
            r.font = n
        end
        if r.color ~= standing then
            if not set(status, "fgcolor", colors[standing]) then hide(r); return false end
            r.color = standing
        end
        if not set(status, "title", title) or not set(countdown, "title", warranty_title)
            or not set(r.group, "visible", "YES") then hide(r); return false end
        -- Set individual visibility after the parent: some native
        -- containers propagate their visible state to their children.
        for i = 1, 3 do
            if not set(r.children[i], "visible", "YES") then hide(r); return false end
        end
        if not set(countdown, "visible", warranty_visible) then hide(r); return false end
        if changed and not call(r.api.Refresh, r.panel) then hide(r); return false end
        if not attached(r) or not fonts_match(r, n)
            or get(function() return status.title end) ~= title
            or get(function() return countdown.title end) ~= warranty_title
            or get(function() return r.group.visible end) ~= "YES"
            or get(function() return countdown.visible end) ~= warranty_visible then
            hide(r)
            return false
        end
        for i = 1, 3 do
            if get(function() return r.children[i].visible end) ~= "YES" then hide(r); return false end
        end
        return true
    end

    return adapter
end
