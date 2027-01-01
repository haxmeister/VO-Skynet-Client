-- Optional native flight HUD adapter. Only create and change our own label.
-- The researched VO HUD exposes original children through numeric indexing;
-- appended IUP children need not appear there. Verify actual native parents.
return function(in_game)
    local adapter = {}
    -- VO may replace a HUD within an interface session. Keep a small
    -- registry so a returning panel cannot receive a duplicate row.
    -- Never dereference non-current native handles. If repeated rebuilds
    -- exhaust this bound, use the chat fallback until interface reload.
    local records, max_records = {}, 8
    local colors = {
        ally = "116 222 134", kos = "255 98 98",
        neutral = "195 213 220", protected = "255 180 85",
    }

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
        for _, name in pairs({"GetType", "GetParent", "label", "Append",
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

    local function live(r)
        -- Check current native anchors before trying any old label handle.
        local current = locate(r.api)
        return current and current.panel == r.panel and current.frame == r.frame
            and parent(r.api, r.label, "vbox") == r.panel
    end

    local function attached(r)
        if not same(r, layout(r.api)) then return false end
        local sixth = child(r.panel, 6)
        return (sixth == nil or sixth == r.label) and child(r.panel, 7) == nil and live(r)
    end

    local function hide(r)
        if not live(r) then return false end
        local changed = false
        if get(function() return r.label.visible end) ~= "NO" then
            call(function() r.label.visible = "NO" end)
            changed = true
        end
        -- Clear private standing text too, even if visibility cannot be set.
        if get(function() return r.label.title end) ~= "" then
            call(function() r.label.title = "" end)
            changed = true
        end
        if changed then call(r.api.Refresh, r.panel) end
        if not live(r) then return false end
        return get(function() return r.label.visible end) == "NO"
            and get(function() return r.label.title end) == ""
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
        if #records == 0 then return end
        local api = capabilities()
        return api and find(locate(api))
    end

    function adapter.Hide()
        local r = active()
        if r then hide(r) end
    end

    local function remove(r)
        if not attached(r) then return false end
        if not call(r.api.Detach, r.label) then return false end
        local ok, p = pcall(r.api.GetParent, r.label)
        if not ok or p ~= nil or not same(r, layout(r.api)) or child(r.panel, 6) ~= nil then return false end
        if not call(r.api.Destroy, r.label) then return false end
        call(r.api.Refresh, r.panel)
        return true
    end

    function adapter.Stop()
        local r = active()
        if not r then return end
        hide(r)
        if remove(r) then forget(r) end
    end

    local function numeric_font(value)
        local n = (type(value) == "number" or type(value) == "string") and tonumber(value)
        if n and n > 0 and n < math.huge then return n end
    end

    local function create(r)
        if #records >= max_records or child(r.panel, 6) ~= nil then return end
        local font = get(function() return r.ship.font end)
        local n = numeric_font(font)
        if not n then return end
        -- Start empty; a partial native attachment must not display intel.
        local w = get(function()
            return r.api.label({title = "", font = font, expand = "HORIZONTAL",
                fgcolor = colors.neutral})
        end)
        if not kind(r.api, w, "label") then return end
        r.label = w
        records[#records+1] = r
        local ok = call(r.api.Append, r.panel, w)
        if not ok or not attached(r) then
            if attached(r) then
                hide(r)
                if remove(r) then forget(r) end
            else
                local read_ok, p = pcall(r.api.GetParent, w)
                if read_ok and p == nil and same(r, layout(r.api)) and child(r.panel, 6) == nil
                    and call(r.api.Destroy, w) then forget(r) end
            end
            return
        end
        local mapped, result = call(r.api.Map, w)
        local actual = attached(r) and numeric_font(get(function() return w.font end))
        if not mapped or (type(result) == "number" and result ~= 0)
            or not actual or math.abs(actual - n) >= 0.01
            or not attached(r) then
            hide(r)
            if remove(r) then forget(r) end
            return
        end
        r.font, r.ready = n, true
        return r
    end

    function adapter.Show(text, standing)
        if not in_game() or type(text) ~= "string" or not colors[standing] then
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
        local title = "Skynet: " .. text
        local changed = false
        if r.font ~= n then
            if not call(function() r.label.font = font end) then hide(r); return false end
            local actual = numeric_font(get(function() return r.label.font end))
            if not actual or math.abs(actual - n) >= 0.01 then hide(r); return false end
            r.font, changed = n, true
        end
        if r.color ~= standing then
            if not call(function() r.label.fgcolor = colors[standing] end) then hide(r); return false end
            r.color, changed = standing, true
        end
        if get(function() return r.label.title end) ~= title then
            if not call(function() r.label.title = title end) then hide(r); return false end
            changed = true
        end
        if get(function() return r.label.visible end) ~= "YES" then
            if not call(function() r.label.visible = "YES" end) then hide(r); return false end
            changed = true
        end
        if changed and not call(r.api.Refresh, r.panel) then hide(r); return false end
        if not attached(r) then hide(r); return false end
        local actual_font = numeric_font(get(function() return r.label.font end))
        if not actual_font or math.abs(actual_font - n) >= 0.01
            or get(function() return r.label.title end) ~= title
            or get(function() return r.label.visible end) ~= "YES" then
            hide(r)
            return false
        end
        return true
    end

    return adapter
end
