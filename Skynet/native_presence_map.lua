-- Optional in-game display of authorized *live* alliance presence.
-- The session owns the network and cache; this adapter only paints
-- colors on the verified native map. Never touch an existing color.
return function(session, native, make_timer, in_game, report_error)
    local adapter = {}
    local wanted, timer = false, nil
    local desired, scope, generation = {}, nil, 0
    local records, record_limit, marker_limit = {}, 8, 256
    local cyan = "0 255 255"
    local status, marked, desired_count, cache_state = "off", 0, 0, "not_logged_in"
    local layout
    local arm, reconcile
    local failed = false

    local function owns(value)
        return type(value) == "string" and value:match("^%s*0%s+255%s+255%s*$") ~= nil
    end
    local function get_id(value)
        return type(value) == "number" and value >= 1 and value <= 9007199254740991
            and value == math.floor(value)
    end
    local function valid_sector(value)
        -- Only known game-sector IDs are safe to pass to the native map.
        return get_id(value) and value <= 8448
    end
    local function color_key(sector)
        return "COLOR" .. string.format("%.0f", sector)
    end
    local function has_owned()
        for _, record in ipairs(records) do
            for _ in pairs(record.owned) do return true end
        end
        return false
    end
    local function stop_timer()
        local old = timer
        timer = nil
        if old then pcall(function() old:Kill() end) end
    end
    local function warn(message)
        if not failed then
            failed = true
            report_error(message)
        end
    end

    -- Remove only our own visible value. A sector with a different
    -- color is owned by the game or another plugin; leave it alone.
    local function clear(record, w, sector)
        local key = color_key(sector)
        local ok, value = native.Attribute(w, key)
        if not ok then return false end
        if owns(value) then
            local wrote = pcall(function() w[key] = nil end)
            local read, after = native.Attribute(w, key)
            if not wrote or not read or owns(after) then return false end
        end
        record.owned[sector] = nil
        return true
    end

    local function paint(record, w, sector)
        local key = color_key(sector)
        local ok, old = native.Attribute(w, key)
        if not ok or old ~= nil then
            record.blocked[sector] = true
            return
        end
        pcall(function() w[key] = cyan end)
        local read, value = native.Attribute(w, key)
        if read and owns(value) then
            record.owned[sector] = true
            return
        end
        -- The live test confirmed readback. Do not retain an unverified
        -- write if a different client treats this attribute differently.
        if not read or value == nil then
            local reset = pcall(function() w[key] = nil end)
            if not reset or not read then
                record.owned[sector] = true -- attempt cleanup again
            end
        end
        record.blocked[sector] = true
        warn("Native presence color could not be verified; use /skynet presence map off")
    end

    reconcile = function(force_search)
        marked, layout = 0, nil
        if not wanted and not has_owned() then status = "off"; return end
        if not in_game() then status = wanted and "waiting for game" or "off"; return end
        local map = native.Locate(force_search)
        if not map then
            for _, record in ipairs(records) do record.was_visible = false end
            status = wanted and "waiting for native map" or "off"
            return
        end
        layout = map.layout
        local w = map.widget
        local record
        for _, existing in ipairs(records) do
            if existing.root == map.root and existing.widget == w then
                record = existing
            else
                existing.was_visible = false
            end
        end
        local visible = native.Visible(map)
        if not record and wanted and visible and desired_count > 0 then
            -- Rebuilt screens can return an earlier PDA. Keep records for
            -- at most eight distinct handles, never write to stale ones.
            -- Reclaim empty records before refusing new handles.
            for i = #records, 1, -1 do
                local any = false
                for _ in pairs(records[i].owned) do any = true; break end
                if not any then table.remove(records, i) end
            end
            if #records >= record_limit then
                warn("Native presence map rebuilt too many times; reload the interface")
                status = "map handle limit"
                return
            end
            record = {root = map.root, widget = w, owned = {}, blocked = {}, generation = generation,
                was_visible = false}
            records[#records+1] = record
        end
        if not record then
            status = not wanted and "off" or (desired_count == 0 and "waiting for alliance members"
                or "waiting for visible map")
            return
        end

        -- The game may retain an attribute value after losing its
        -- rendered color. Repaint once when a map reopens or on an
        -- explicit refresh, even when COLOR readback still matches.
        local redraw = visible and wanted and (record.redraw or not record.was_visible)
        record.was_visible = visible
        if redraw then record.blocked = {} end

        -- Invalidation/new alliance first clears all markers from the
        -- old scope, including any retained on a returning map handle.
        local old_scope = record.generation ~= generation
        local cleanup_ok = true
        for sector in pairs(record.owned) do
            if old_scope or redraw or not wanted or not desired[sector] then
                if not clear(record, w, sector) then cleanup_ok = false end
            end
        end
        if not cleanup_ok then
            warn("Native presence color cleanup failed; reload the interface if colors remain")
            if redraw then record.redraw = true end
            status = "cleanup pending"
            return
        end
        if redraw then record.redraw = false end
        if old_scope then
            record.generation, record.blocked = generation, {}
        end
        for sector in pairs(record.blocked) do
            if not desired[sector] then record.blocked[sector] = nil end
        end
        if not wanted then status = "off"; return end
        if desired_count == 0 then status = "waiting for alliance members"; return end
        if not visible then status = "waiting for visible map"; return end

        -- The map can recreate its color attributes when changing view.
        -- Check only the colors we own, and restore missing ones from
        -- the current cache. Never replace a non-nil external color.
        for sector in pairs(record.owned) do
            local ok, value = native.Attribute(w, color_key(sector))
            if ok and not owns(value) then
                record.owned[sector] = nil
                if value ~= nil then record.blocked[sector] = true end
            end
        end
        for sector in pairs(desired) do
            if not record.owned[sector] and not record.blocked[sector] then paint(record, w, sector) end
        end
        for _ in pairs(record.owned) do marked = marked + 1 end
        status = "visible"
    end

    -- Presence changes are event driven. A single local timer checks
    -- map visibility/rebuilds only while there is something to display
    -- or clean up. It never sends a server request or copies the roster.
    arm = function()
        if timer or not in_game() or not ((wanted and desired_count > 0) or has_owned()) then return end
        local ok, next_timer = pcall(make_timer)
        if not ok or not next_timer then
            warn("Native presence map timer unavailable; use /skynet presence map refresh")
            return
        end
        timer = next_timer
        local armed, result = pcall(function()
            return next_timer:SetTimeout(500, function()
                if timer ~= next_timer then return end
                timer = nil
                if not in_game() then return end
                local ok = pcall(reconcile)
                if not ok then
                    warn("Native presence map update failed; use /skynet presence map refresh")
                end
                arm()
            end)
        end)
        if not armed or result == false then
            if timer == next_timer then timer = nil end
            pcall(function() next_timer:Kill() end)
            warn("Native presence map timer unavailable; use /skynet presence map refresh")
        end
    end

    function adapter.StateChanged(force_search)
        local next_scope, fresh, count = nil, {}, 0
        if wanted and in_game() then
            local snapshot = session.GetPresence()
            cache_state = type(snapshot) == "table" and snapshot.state or "unknown"
            if type(snapshot) == "table" and snapshot.state == "ready"
                and get_id(snapshot.connection_id) and get_id(snapshot.character_id)
                and get_id(snapshot.alliance_id) and type(snapshot.characters) == "table" then
                next_scope = tostring(snapshot.connection_id) .. ":" .. tostring(snapshot.character_id)
                    .. ":" .. tostring(snapshot.alliance_id)
                for _, row in ipairs(snapshot.characters) do
                    if type(row) == "table" and get_id(row.id) and row.id ~= snapshot.character_id
                        and valid_sector(row.sector) and not fresh[row.sector] then
                        fresh[row.sector] = true
                        count = count + 1
                        if count > marker_limit then
                            fresh, count, next_scope = {}, 0, nil
                            warn("Too many alliance sectors for the native map; markers hidden")
                            break
                        end
                    end
                end
            end
        end
        if next_scope ~= scope then generation, scope = generation + 1, next_scope end
        desired, desired_count = fresh, count
        reconcile(force_search)
        if (wanted and desired_count > 0) or has_owned() then arm() else stop_timer() end
    end

    function adapter.Enable()
        if not in_game() then return nil, "Enter the game first" end
        wanted = true
        return adapter.Refresh()
    end
    function adapter.Disable()
        wanted = false
        adapter.StateChanged()
        return true
    end
    function adapter.Refresh()
        failed = false
        for _, record in ipairs(records) do
            record.blocked, record.redraw = {}, true
        end
        adapter.StateChanged(true)
        return true
    end
    function adapter.Resume()
        adapter.StateChanged()
    end
    function adapter.StopGame()
        desired, desired_count, scope = {}, 0, nil
        generation = generation + 1
        reconcile()
        stop_timer()
        cache_state = "not_logged_in"
        status = wanted and "waiting for game" or "off"
    end
    function adapter.Status()
        return (wanted and "on" or "off") .. " (" .. status
            .. (wanted and "; roster: " .. tostring(cache_state) or "")
            .. (wanted and layout and "; " .. layout .. " PDA" or "")
            .. (has_owned() and marked == 0 and "; retained colors pending map access" or "")
            .. "; " .. tostring(marked) .. " marked, " .. tostring(desired_count) .. " live alliance sectors)"
    end
    return adapter
end
