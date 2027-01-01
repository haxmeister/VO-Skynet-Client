-- Optional read-only intelligence in the native character-info (K) dialog.
-- Use the verified title and permanent VO ID, never the current flight target.
-- The server's existing cache is our only source of standing/warranty data.
return function(session, make_timer, in_game)
    local adapter = {}
    local records, limit = {}, 8
    local observing, stopped, timer, generation, timer_kind = false, false, nil, 0, nil
    local evaluate
    local amber = "255 180 85"
    local colors = {ally="116 222 134", kos="255 98 98", neutral="195 213 220",
        unknown="195 213 220"}
    local names = {ally="Ally", kos="KOS", neutral="Neutral", unknown="Unknown"}

    local function get(fn)
        local ok, result = pcall(fn)
        if ok then return result end
    end

    local function call(fn, ...)
        local ok, result = pcall(fn, ...)
        return ok and result ~= false, result
    end

    local function live_game()
        return not stopped and in_game()
    end

    local function capabilities()
        if not live_game() then return end
        local api = get(function() return iup end)
        if not api then return end
        for _, name in ipairs({"GetType", "GetParent", "label", "vbox",
            "stationsubsubframebg", "Append", "Map", "Refresh", "Detach", "Destroy"}) do
            if type(get(function() return api[name] end)) ~= "function" then return end
        end
        return api
    end

    local function kind(api, w, expected)
        return type(w) == "userdata" and get(function() return api.GetType(w) end) == expected
    end

    local function child(w, index)
        return get(function() return w[index] end)
    end

    local function layout(api, clearing)
        if not live_game() then return end
        local menu = get(function() return CharInfoMenu end)
        if not kind(api, menu, "dialog") or get(function() return menu.visible end) ~= "YES" then return end
        local function at(w, i, expected)
            local c = w and child(w, i)
            if type(c) ~= "userdata" or get(function() return api.GetParent(c) end) ~= w then return end
            if not expected or kind(api, c, expected) then return c end
        end
        local top = at(menu, 1)
        local outer = at(top, 1, "frame")
        local inner = at(outer, 1, "frame")
        local main = at(inner, 1, "vbox")
        local header = at(main, 1, "vbox")
        local title = at(header, 1, "label")
        local details = at(main, 2, "vbox")
        local split = at(details, 1, "hbox")
        local statistics = at(split, 1, "vbox")
        local stat_title = at(statistics, 1, "label")
        local stat_body = at(statistics, 2, "multiline")
        local column = at(split, 2, "vbox")
        local heading = at(column, 1, "label")
        local factions = at(column, 2, "vbox")
        if clearing then
            if heading and factions and get(function() return heading.title end) == "Faction Standings:" then
                return {api=api, menu=menu, column=column}
            end
            return
        end
        local actions = at(main, 3, "vbox")
        local buttons1 = at(actions, 1, "hbox")
        local buttons2 = at(actions, 2, "hbox")
        local give = at(buttons1, 1, "button")
        local close = at(buttons2, 6, "button")
        if not title or not stat_title or not stat_body or not heading or not factions
            or not give or not close
            or get(function() return stat_title.title end) ~= "Statistics:"
            or get(function() return heading.title end) ~= "Faction Standings:"
            or get(function() return give.title end) ~= "Give Money"
            or get(function() return close.title end) ~= "Close" then return end
        local anchors = {top, outer, inner, main, header, title, details, split,
            statistics, stat_title, stat_body, heading, factions, actions, buttons1, buttons2, give, close}
        return {api=api, menu=menu, column=column, title=title, heading=heading,
            buttons1=buttons1, anchors=anchors}
    end

    local function same(r, current)
        if not current or r.menu ~= current.menu or r.column ~= current.column then return false end
        for i, w in ipairs(r.anchors) do if current.anchors[i] ~= w then return false end end
        return true
    end

    local function valid_id(id)
        return type(id) == "number" and id >= 1 and id <= 999999999999999 and id == math.floor(id)
    end

    local function identity(r)
        local raw = get(function() return r.title.title end)
        if type(raw) ~= "string" or #raw > 256 then return end
        local body = raw:gsub("\127%x%x%x%x%x%x", ""):match("^Information for (.+)$")
        if not body or body:find("[%z\1-\31\127]") or body:match("^%s") or body:match("%s$")
            or body:sub(1,1) == "*" then return end
        local tag, bare = body:match("^%[([^%[%]]+)%] (.+)$")
        if bare and bare:sub(1,1) == "*" then return end
        local name, id, ambiguous
        local function candidate(value, guild)
            local found = get(function() return GetCharacterIDByName(value) end)
            if not valid_id(found) or get(function() return GetPlayerName(found) end) ~= value then return end
            if guild and get(function() return GetGuildTag(found) end) ~= guild then return end
            if id and (id ~= found or name ~= value) then ambiguous = true; return end
            name, id = value, found
        end
        candidate(body)
        if tag and #tag <= 32 then candidate(bare, tag) end
        if ambiguous or not id then return end
        local own = get(function() return GetCharacterID() end)
        if not valid_id(own) or own == id then return end
        -- The live probe verified round-trip and radar agreement. Until
        -- out-of-sector identity is independently verified, fail closed.
        local matched, conflict, count = false, false, 0
        local ok = pcall(function()
            ForEachPlayer(function(player)
                count = count + 1
                if count <= 2048 and valid_id(player) and GetPlayerName(player) == name then
                    if player == id then matched = true else conflict = true end
                end
            end)
        end)
        if not ok or count > 2048 or not matched or conflict
            or not same(r, layout(r.api)) or get(function() return r.title.title end) ~= raw then return end
        return name, id, raw
    end

    local function members(api, node)
        if not node or not kind(api, node.handle, node.class) then return false end
        if node.children then
            for i, sub in ipairs(node.children) do
                if child(node.handle, i) ~= sub.handle
                    or get(function() return api.GetParent(sub.handle) end) ~= node.handle
                    or not members(api, sub) then return false end
            end
            if child(node.handle, #node.children + 1) ~= nil then return false end
        end
        return true
    end

    local function attached(r, current)
        if not r.tree or not current or r.menu ~= current.menu or r.column ~= current.column then return false end
        local group = r.tree.handle
        local third = child(r.column, 3)
        return (third == nil or third == group) and child(r.column, 4) == nil
            and get(function() return r.api.GetParent(group) end) == r.column and members(r.api, r.tree)
    end

    local function find(current)
        if current then
            for _, r in ipairs(records) do
                if current.menu == r.menu and current.column == r.column then return r end
            end
        end
    end

    local function clear(r, current)
        if not attached(r, current) then return false end
        local changed = false
        if get(function() return r.tree.handle.visible end) ~= "NO" then
            call(function() r.tree.handle.visible = "NO" end)
            changed = true
        end
        for _, w in ipairs({r.standing, r.warranty}) do
            if get(function() return w.title end) ~= "" then
                call(function() w.title = "" end)
                changed = true
            end
        end
        if changed then call(r.api.Refresh, r.column) end
        if not attached(r, layout(r.api, true)) then return false end
        return get(function() return r.tree.handle.visible end) == "NO"
            and get(function() return r.standing.title end) == ""
            and get(function() return r.warranty.title end) == ""
    end

    local function clear_current()
        local api = capabilities()
        local current = api and layout(api, true)
        local r = find(current)
        if r then clear(r, current) end
    end

    local function remove(r, current)
        if not attached(r, current) or not call(r.api.Detach, r.tree.handle) then return false end
        local ok, p = pcall(r.api.GetParent, r.tree.handle)
        if not ok or p ~= nil or not same(r, layout(r.api)) or child(r.column, 3) ~= nil
            or not members(r.api, r.tree) then return false end
        if not call(r.api.Destroy, r.tree.handle) then return false end
        r.tree, r.ready = nil, false
        call(r.api.Refresh, r.column)
        return true
    end

    local function create(r)
        if #records >= limit or child(r.column, 3) ~= nil then return end
        records[#records+1] = r
        local api, roots, created = r.api, {}, {}
        local function discard()
            for node in pairs(roots) do
                local ok, p = pcall(api.GetParent, node.handle)
                if ok and p == nil and members(api, node) then call(api.Destroy, node.handle) end
            end
        end
        local function make(class, opts, children, constructor)
            for i, sub in ipairs(children or {}) do
                local ok, parent = pcall(api.GetParent, sub.handle)
                if not roots[sub] or not ok or parent ~= nil or not members(api, sub) then return end
                opts[i] = sub.handle
            end
            local w = get(function() return api[constructor or class](opts) end)
            if constructor then
                local actual = type(w) == "userdata" and get(function() return api.GetType(w) end)
                if actual ~= "frame" and actual ~= "vbox" and actual ~= "hbox" and actual ~= "cbox" then return end
                class = actual
            end
            if not kind(api, w, class) or created[w] then return end
            local ok, p = pcall(api.GetParent, w)
            if not ok or p ~= nil then return end
            local node = {class=class, handle=w, children=children}
            created[w] = true
            if not members(api, node) then return end
            for _, sub in ipairs(children or {}) do roots[sub] = nil end
            roots[node] = true
            return node
        end
        local font = get(function() return r.heading.font end)
        if type(font) ~= "string" and type(font) ~= "number" then font = nil end
        if type(font) == "string" and (#font == 0 or #font > 128 or font:find("[%c\127]")) then font = nil end
        local function label(text, color)
            return make("label", {title=text, font=font, fgcolor=color, expand="HORIZONTAL"})
        end
        local native_gap = get(function() return r.buttons1.gap end)
        local gap = tonumber(native_gap)
        if not gap or not (gap > 0 and gap < math.huge) then
            local raster = get(function() return r.heading.rastersize end)
            local height = type(raster) == "string" and tonumber(raster:match("^%s*%d+%s*[xX]%s*(%d+)%s*$"))
            gap = height and height > 0 and math.max(1, math.floor(height/3+0.5)) or nil
        end
        local padding = gap and math.ceil(gap*1.5)
        local margin = padding and padding .. "x" .. padding or nil
        local spacer, heading, standing, warranty = label(" ", colors.neutral),
            label("SKYNET", amber), label("", colors.neutral), label("", amber)
        local content = spacer and heading and standing and warranty and make("vbox",
            {expand="HORIZONTAL", gap=gap and math.max(1,math.floor(gap/2+0.5)), margin=margin},
            {heading, standing, warranty})
        local frame = content and make("frame", {expand="HORIZONTAL"}, {content}, "stationsubsubframebg")
        local tree = frame and make("vbox", {expand="HORIZONTAL", gap=0, margin="0x0", visible="NO"},
            {spacer, frame})
        if not tree then discard(); return end
        r.tree, r.standing, r.warranty = tree, standing.handle, warranty.handle
        -- Never append if the dialog changed during construction.
        if not same(r, layout(api)) or child(r.column,3) ~= nil then discard(); r.tree = nil; return end
        local ok = call(api.Append, r.column, tree.handle)
        if not ok or not attached(r, layout(api)) then
            if attached(r, layout(api)) then clear(r, layout(api)); remove(r, layout(api))
            else
                local read_ok, p = pcall(api.GetParent, tree.handle)
                if read_ok and p == nil and same(r, layout(api)) and members(api,tree) then discard() end
            end
            -- Do not dereference a failed or uncertain owned subtree later.
            r.tree = nil
            return
        end
        local mapped, result = call(api.Map, tree.handle)
        if not mapped or (type(result) == "number" and result ~= 0)
            or not call(api.Refresh, r.column) or not attached(r, layout(api)) then
            clear(r, layout(api)); remove(r, layout(api))
            r.tree = nil
            return
        end
        r.ready = true
        return r
    end

    local function context()
        local prefs = session.GetRemoteSettings()
        local scope = session.GetStandings()
        local account = session.GetAccount()
        if account.state ~= "logged_in" or not account.character
            or account.connection_id ~= scope.connection_id or account.character.id ~= scope.character_id
            or account.character.vo_character_id ~= get(function() return GetCharacterID() end)
            or prefs.state ~= "ready" or scope.state ~= "ready"
            or not prefs.character.show_target_standing
            or prefs.connection_id ~= scope.connection_id or prefs.character_id ~= scope.character_id then return end
        return scope
    end

    local function duration(seconds)
        local total = math.floor(seconds)
        local hours = math.floor(total/3600)
        if hours >= 24 then
            return string.format("%.0fd %02.0fh %02.0fm", math.floor(hours/24), hours%24, math.floor(total/60)%60)
        end
        return string.format("%02d:%02d:%02d", hours, math.floor(total/60)%60, total%60)
    end

    local function display(r, current, entry, raw)
        if not attached(r,current) or get(function() return current.title.title end) ~= raw then return false end
        local base = entry and entry.standing or "unknown"
        if not names[base] then return false end
        local warranty = "Warranty: None"
        if entry and entry.warranty_expires_at then
            local remaining = entry.warranty_remaining_seconds
            if type(remaining) ~= "number" or remaining < 0 or remaining == math.huge or remaining ~= remaining then
                warranty = "Warranty: Status unavailable"
            elseif remaining > 0 then warranty = "Warranty: " .. duration(remaining) .. " (Protected)"
            else warranty = "Warranty: Expired" end
        end
        local changed = false
        local function set(w, key, val)
            if get(function() return w[key] end) == val then return true end
            changed = true
            return call(function() w[key] = val end)
        end
        if not set(r.standing,"title","Standing: " .. names[base])
            or not set(r.standing,"fgcolor",colors[base])
            or not set(r.warranty,"title",warranty)
            or not set(r.warranty,"fgcolor",entry and entry.effective_standing == "protected" and amber or colors.neutral)
            or not set(r.tree.handle,"visible","YES") then return false end
        if changed and not call(r.api.Refresh,r.column) then return false end
        local fresh = layout(r.api)
        return attached(r,fresh) and same(current,fresh) and get(function() return current.title.title end) == raw
            and get(function() return r.standing.title end) == "Standing: " .. names[base]
            and get(function() return r.warranty.title end) == warranty
            and get(function() return r.tree.handle.visible end) == "YES"
    end

    local function cancel()
        generation = generation + 1
        local old = timer
        timer, timer_kind = nil, nil
        if old then pcall(function() old:Kill() end) end
    end

    local function schedule(delay, retry)
        cancel()
        local token, next_timer = generation, get(make_timer)
        if not next_timer then return false end
        timer, timer_kind = next_timer, delay < 1000 and "settle" or "poll"
        local ok, result = pcall(function()
            return next_timer:SetTimeout(delay,function()
                if generation ~= token or timer ~= next_timer or not live_game() then return end
                timer, timer_kind = nil, nil
                if not pcall(evaluate,retry) then pcall(clear_current); observing = false end
            end)
        end)
        if not ok or result == false then cancel(); return false end
        return true
    end

    evaluate = function(retry)
        if not observing or not live_game() then return end
        local api = capabilities()
        local current = api and layout(api)
        if not current then
            clear_current()
            if retry and api and schedule(175,false) then return end
            observing = false
            return
        end
        local r = find(current)
        local scope = context()
        local name, id, raw
        if scope then name,id,raw = identity(current) end
        local entry, err
        if name then entry,err = session.GetStanding(id) end
        if not name or err then
            if r then clear(r,current) end
        else
            if not r then r = create(current) end
            local fresh, access = layout(api), context()
            if r and r.ready and (not same(current,fresh) or not access
                or access.connection_id ~= scope.connection_id or access.character_id ~= scope.character_id
                or access.alliance_id ~= scope.alliance_id or access.revision ~= scope.revision
                or not display(r,fresh,entry,raw)) then clear(r,layout(api,true)) end
        end
        -- One local timer only while a recognized K dialog is open.
        -- It verifies the displayed name again, updates expiry, and stops
        -- when the window closes even if a Close button emits no event.
        if not schedule(1000,false) and r then clear(r,layout(api)) end
    end

    function adapter.Toggle()
        if not live_game() then return end
        -- Clear an existing visible row immediately, then let VO settle
        -- the new title. Never touch a closed or replaced dialog.
        local api = capabilities()
        local current = api and layout(api,true)
        local r = find(current)
        if r then clear(r,current) end
        observing = api ~= nil
        if observing and not schedule(125,true) then observing = false end
    end

    function adapter.StateChanged()
        if not observing or not live_game() or timer_kind == "settle" then return end
        cancel()
        if not pcall(evaluate,false) then pcall(clear_current); observing = false end
    end

    function adapter.Reset()
        cancel()
        observing = false
        if live_game() then clear_current() end
    end

    function adapter.Stop()
        stopped = true
        cancel()
        observing = false
        -- VO can destroy native handles before UNLOAD_INTERFACE.
        records = {}
    end

    return adapter
end
