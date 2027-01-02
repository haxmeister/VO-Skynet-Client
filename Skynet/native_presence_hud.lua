-- A passive, optional flight HUD panel. Never create/show a dialog:
-- VO's HUD must retain keyboard and mouse focus. No RPCs. Only the
-- optional sighting panel needs a timer to age its active leases.
-- One shared native host keeps both frames centered as a single row.
-- The factory is loaded once per interface and used by both adapters.
local hosts = {}
return function(session, in_game, character_label, remote_appearance, get_faction, options)
    local adapter = {}
    options = options or {}
    local ticker
    local wanted, hud_shown = true, true
    local status, shown_count = "waiting for game", 0
    local slot_name = options.kind == "sightings" and "sightings" or "presence"
    local displayed_locations = {}
    local records, limit, max_records = {}, 6, 8

    local function get(fn)
        local ok, value = pcall(fn)
        if ok then return value end
    end
    local function call(fn, ...)
        local ok, value = pcall(fn, ...)
        return ok and value ~= false, value
    end
    local function api_for_hud()
        local api = get(function() return iup end)
        if type(api) ~= "table" then return end
        for _, name in ipairs({"GetType", "GetParent", "label", "vbox", "Append", "Map", "Refresh", "Detach", "Destroy"}) do
            if type(get(function() return api[name] end)) ~= "function" then return end
        end
        return api
    end
    local function kind(api, w)
        if type(w) == "userdata" then return get(function() return api.GetType(w) end) end
    end
    local function parent(api, w)
        return get(function() return api.GetParent(w) end)
    end
    local function find(hud, anchor)
        for _, r in ipairs(records) do
            if r.hud == hud and r.anchor == anchor then return r end
        end
    end
    local function host_owned(host)
        if not host or not host.group or parent(host.api, host.group) ~= host.anchor then return false end
        if not host.slots or parent(host.api, host.slots.presence) ~= host.holder
            or parent(host.api, host.slots.sightings) ~= host.holder then return false end
        local w = host.holder
        for _ = 1, 4 do
            if w == host.group then return true end
            w = parent(host.api, w)
            if not w then return false end
        end
        return false
    end
    local function find_host(hud, anchor)
        for _, host in ipairs(hosts) do
            if host.hud == hud and host.anchor == anchor and host_owned(host) then return host end
        end
    end
    local function locate()
        if not in_game() then return end
        local hud = get(function() return HUD end)
        local api = api_for_hud()
        if type(hud) ~= "table" or not api then return end
        -- The original Skynet/Skynet2 used this dedicated overlay layer.
        -- Current HUDs can also have empty auxiliary boxes. Never use
        -- ordinary target, chat, weapons, radar, or navigation widgets.
        for _, r in ipairs(records) do
            if r.hud == hud and get(function() return hud[r.name] end) == r.anchor
                and kind(api, r.anchor) then
                return {api=api, hud=hud, anchor=r.anchor, name=r.name, overlay=r.name == "pluginlayer"}
            end
        end
        local plugin = get(function() return hud.pluginlayer end)
        local plugin_kind = kind(api, plugin)
        if plugin_kind and plugin_kind ~= "dialog" and plugin_kind ~= "label"
            and type(get(function() return api.hbox end)) == "function"
            and type(get(function() return api.fill end)) == "function" then
            return {api=api, hud=hud, anchor=plugin, name="pluginlayer", overlay=true}
        end
        for _, name in ipairs({"layer3_other1", "layer3_other2"}) do
            local anchor = get(function() return hud[name] end)
            local class = kind(api, anchor)
            if (class == "vbox" or class == "hbox")
                and (find(hud, anchor) or find_host(hud, anchor) or get(function() return anchor[1] end) == nil) then
                return {api=api, hud=hud, anchor=anchor, name=name}
            end
        end
    end
    local function owned(current, r)
        if not current or not r or current.hud ~= r.hud or current.anchor ~= r.anchor
            or not r.group or not host_owned(r.host)
            or r.slot ~= r.host.slots[slot_name] or parent(r.api, r.group) ~= r.slot then return false end
        for _, w in ipairs(r.labels) do
            if kind(r.api, w) ~= "label" or parent(r.api, w) ~= r.content then return false end
        end
        -- Prove that the label box is still inside our appended group.
        local w = r.content
        for _ = 1, 5 do
            if w == r.group then return true end
            w = parent(r.api, w)
            if not w then return false end
        end
        return false
    end
    local function set(w, key, value)
        if get(function() return w[key] end) == value then return true, false end
        local ok = call(function() w[key] = value end)
        return ok and get(function() return w[key] end) == value, true
    end
    local function hide(current, r)
        if not owned(current, r) then return end
        local changed = false
        local _, touched = set(r.group, "visible", "NO")
        changed = touched
        for _, w in ipairs(r.labels) do
            local _, updated = set(w, "title", "")
            changed = changed or updated
        end
        if changed then call(r.api.Refresh, r.host.group) end
    end
    local function hide_current()
        if #records == 0 then return end
        local current = locate()
        if current then hide(current, find(current.hud, current.anchor)) end
    end
    local function remove(current, r)
        if not owned(current, r) then return end
        hide(current, r)
        if not call(r.api.Detach, r.group) or parent(r.api, r.group) ~= nil then return end
        if call(r.api.Destroy, r.group) then
            for i, record in ipairs(records) do
                if record == r then table.remove(records, i); break end
            end
            local host = r.host
            if host_owned(host) and get(function() return host.slots.presence[1] end) == nil
                and get(function() return host.slots.sightings[1] end) == nil
                and call(r.api.Detach, host.group) and parent(r.api, host.group) == nil then
                if call(r.api.Destroy, host.group) then
                    for i, item in ipairs(hosts) do
                        if item == host then table.remove(hosts, i); break end
                    end
                end
            end
            call(r.api.Refresh, r.anchor)
        end
    end

    local function create(current)
        if #records >= max_records then return end
        local api = current.api
        -- Target ship label uses the native numeric font. Old Skynet
        -- also used Font.H3 * HUD_SCALE; fall back to that if available.
        local font = get(function() return tonumber(current.hud.targetshiptype.font) end)
            or get(function() return Font.H3 * HUD_SCALE * 0.75 end)
        if type(font) ~= "number" or font <= 0 or font >= math.huge then return end
        local r = {hud=current.hud, anchor=current.anchor, name=current.name, api=api, labels={}}
        records[#records+1] = r -- reserve once; do not loop on partial construction
        local detached = {}
        local function make(name, props)
            local w = get(function() return api[name](props) end)
            if not kind(api, w) or parent(api, w) ~= nil then return end
            detached[#detached+1] = w
            return w
        end
        local function discard()
            -- Identify disjoint roots before destroying any widget;
            -- Destroy can recursively invalidate all its children.
            local roots = {}
            for _, w in ipairs(detached) do
                if kind(api, w) and parent(api, w) == nil then roots[#roots+1] = w end
            end
            for _, w in ipairs(roots) do call(api.Destroy, w) end
            r.group, r.content, r.labels = nil, nil, {}
        end
        local props = {gap=1, margin="7x4", alignment="ALEFT", expand="NO"}
        -- Invisible IUP labels can still reserve layout height. Use
        -- just a heading and a multiline body sized to the actual roster.
        for i = 1, 2 do
            local w = make("label", {title="", font=font, expand="HORIZONTAL",
                alignment="ALEFT", fgcolor=i == 1 and "255 180 85" or "185 240 240"})
            if not w then discard(); return end
            props[i], r.labels[i] = w, w
        end
        r.content = make("vbox", props)
        if not r.content then discard(); return end
        local panel = r.content
        if type(get(function() return api.hudrightframe end)) == "function" then
            local frame = make("hudrightframe", {r.content, border="2 2 2 2", expand="NO"})
            if frame then panel = frame
            elseif parent(api, r.content) ~= nil then discard(); return end
        end
        r.group = panel
        if not set(panel, "visible", "NO") then discard(); return end
        local host = find_host(current.hud, current.anchor)
        local new_host = not host
        if new_host then
            -- Fixed, empty native slots give the alliance frame the
            -- left position even when sighting permission arrives first
            -- or the user toggles either panel. No native reordering.
            local left_slot = make("vbox", {slot_name == "presence" and panel or nil, expand="NO"})
            local right_slot = make("vbox", {slot_name == "sightings" and panel or nil, expand="NO"})
            if not left_slot or not right_slot then discard(); return end
            local holder_kind = type(get(function() return api.hbox end)) == "function" and "hbox" or "vbox"
            local holder = make(holder_kind, {left_slot, right_slot, gap=8, expand="NO", alignment="ATOP"})
            if not holder then discard(); return end
            host = {hud=current.hud, anchor=current.anchor, api=api, holder=holder, group=holder,
                slots={presence=left_slot, sightings=right_slot}}
            if current.overlay then
                local left, right = make("fill", {}), make("fill", {})
                local top, bottom = make("fill", {size="%76"}), make("fill", {})
                if not left or not right or not top or not bottom then discard(); return end
                local row = make("hbox", {left, holder, right, expand="HORIZONTAL", alignment="ATOP"})
                if not row then discard(); return end
                host.group = make("vbox", {top, row, bottom, expand="YES", alignment="ACENTER"})
                if not host.group then discard(); return end
            end
            r.host, r.slot = host, host.slots[slot_name]
            if not call(api.Append, r.anchor, host.group) or not owned(current, r) then
                if owned(current, r) then remove(current, r)
                elseif parent(api, host.group) == nil then discard() end
                return
            end
            hosts[#hosts+1] = host
        else
            r.host, r.slot = host, host.slots[slot_name]
            if get(function() return r.slot[1] end) ~= nil then discard(); return end
            if not call(api.Append, r.slot, panel) or not owned(current, r) then
                if owned(current, r) then remove(current, r)
                elseif parent(api, panel) == nil then discard() end
                return
            end
        end
        local ok, result = call(api.Map, new_host and host.group or panel)
        if not ok or (type(result) == "number" and result ~= 0) or not owned(current, r) then
            remove(current, r)
            return
        end
        r.ready = true
        return r
    end

    local function clean(value, max)
        if type(value) ~= "string" or value == "" then return "Unknown" end
        value = value:gsub("%c", "?")
        if #value > max then value = value:sub(1, max-3) .. "..." end
        return value
    end
    local neutral = "\127B9F0F0"
    local function rows(snapshot)
        local lines, count, locations = {}, 0, {}
        for _, row in ipairs(snapshot.characters) do
            if row.id ~= snapshot.character_id then
                count = count+1
                if count <= limit then
                    local label, color = character_label(clean(row.name, 32), remote_appearance(row), neutral)
                    -- Only deduplicate locations actually displayed. A
                    -- row with no location (or below the row limit) is
                    -- still useful in the sightings HUD.
                    if row.sector then locations[string.lower(row.name)] = true end
                    local sector = row.sector and clean(row.sector_name, 28) or "Unknown sector"
                    local info = row.sector and get_faction(row.sector_faction_id)
                    local sector_label, sector_color = character_label(sector, info, neutral)
                    lines[count] = color .. label .. neutral .. " - "
                        .. sector_color .. sector_label .. neutral
                end
            end
        end
        if count == 0 then lines[1] = "No other members online" end
        if count > limit then lines[#lines+1] = "+ " .. (count-limit) .. " more  (/skynet presence)" end
        return {"SKYNET | ALLIANCE (" .. count .. ")", table.concat(lines, "\n")}, count, locations
    end

    local function refresh()
        shown_count, displayed_locations = 0, {}
        if not wanted then hide_current(); status = "off"; return end
        if not in_game() then status = "waiting for game"; return end
        local snapshot = options.snapshot and options.snapshot() or session.GetPresence()
        local ready = snapshot.state == "ready" and
            (options.ready and options.ready(snapshot) or not options.ready and type(snapshot.characters) == "table")
        if not ready then
            hide_current()
            status = (options.kind or "roster") .. ": " .. tostring(snapshot.state)
            if snapshot.state == "ready" and options.ready then status = "receive permission required" end
            return
        end
        local current = locate()
        if not current then status = "no supported HUD layer"; return end
        local r = find(current.hud, current.anchor)
        if not hud_shown then
            hide(current, r); status = "waiting for flight HUD"; return
        end
        if not r then r = create(current) end
        if not r or not r.ready or not owned(current, r) then
            hide(current, r); status = "HUD panel unavailable"; return
        end
        local titles, count, locations
        if options.rows then titles, count = options.rows(snapshot, clean, limit, neutral)
        else titles, count, locations = rows(snapshot) end
        local ok, changed = set(r.group, "visible", "YES")
        if not ok then hide(current, r); status = "HUD panel unavailable"; return end
        for i, w in ipairs(r.labels) do
            local title = titles[i] or ""
            local text_ok, updated = set(w, "title", title)
            local vis_ok, vis_changed = set(w, "visible", title ~= "" and "YES" or "NO")
            if not text_ok or not vis_ok then hide(current, r); status = "HUD panel unavailable"; return end
            changed = changed or updated or vis_changed
        end
        if changed and not call(r.api.Refresh, r.host.group) then
            hide(current, r); status = "HUD refresh failed"; return
        end
        shown_count, displayed_locations = count, locations or {}
        status = "visible via HUD." .. current.name
    end
    local function stop_ticker()
        local old = ticker
        ticker = nil
        if old then call(function() old:Kill() end) end
    end
    function adapter.StateChanged()
        refresh()
        if not options.make_timer then return end
        if not wanted or not hud_shown or not in_game() or shown_count == 0 then
            stop_ticker()
            return
        end
        if ticker then return end
        local timer = get(options.make_timer)
        if not timer then return end
        ticker = timer
        local armed = call(function()
            return timer:SetTimeout(1000, function()
                if ticker ~= timer then return end
                ticker = nil
                adapter.StateChanged()
            end)
        end)
        if not armed and ticker == timer then stop_ticker() end
    end
    function adapter.Enable()
        wanted = true
        adapter.StateChanged()
        return true
    end
    function adapter.Disable()
        wanted = false
        if #records > 0 then
            local current = locate()
            if current then remove(current, find(current.hud, current.anchor)) end
        end
        adapter.StateChanged()
        return true
    end
    function adapter.Toggle()
        if wanted then return adapter.Disable() else return adapter.Enable() end
    end
    function adapter.HUDShown()
        hud_shown = true
        adapter.StateChanged()
    end
    function adapter.HUDHidden()
        hud_shown = false
        stop_ticker()
        hide_current()
        shown_count, displayed_locations = 0, {}
        status = wanted and "waiting for flight HUD" or "off"
    end
    function adapter.StopGame()
        -- Native widgets may already be destroyed during teardown.
        -- Never dereference them after the game's in_game flag clears.
        stop_ticker()
        if in_game() then hide_current() end
        hud_shown, shown_count, displayed_locations = false, 0, {}
        status = wanted and "waiting for game" or "off"
    end
    function adapter.DisplayedLocations()
        local copy = {}
        for name in pairs(displayed_locations) do copy[name] = true end
        return copy
    end
    function adapter.Status()
        return (wanted and "on" or "off") .. " (" .. status .. "; " .. shown_count
            .. (options.kind == "sightings" and (shown_count == 1 and " sighting)" or " sightings)")
                or (shown_count == 1 and " other member online)" or " other members online)"))
    end
    return adapter
end
