-- Ordinary plugin Lua. The entered/left event argument is not trusted as
-- a character ID. Enumerate after the sector's player list has settled.
return function(session, make_timer, context, foreach, player_name, lookup, get_appearance, get_alignment)
    local observer, timer, delay = {}, nil, nil
    local function cancel()
        local old = timer
        timer, delay = nil, nil
        if old then pcall(function() old:Kill() end) end
    end
    local function valid_id(id)
        return type(id) == "number" and id >= 1 and id <= 999999999999999 and id == math.floor(id)
    end

    -- This is also useful as a local-only in-game API probe. A name must
    -- round-trip through the same APIs used by the verified target resolver.
    function observer.Scan()
        local ok, sector, own = pcall(context)
        if not ok or not sector or not valid_id(own) then return nil, "No active sector" end
        local by_name, by_id, players = {}, {}, {}
        local read = pcall(function()
            foreach(function(id)
                if not valid_id(id) or id == own or by_id[id] then return end
                local named, name = pcall(player_name, id)
                if not named or type(name) ~= "string" or not name:find("%S") or #name > 256
                    or name:sub(1,1) == "*" or name:find("[%z\1-\31\127]") then return end
                by_id[id] = name
                if by_name[name] ~= nil then by_name[name] = false else by_name[name] = id end
            end)
        end)
        if not read then return nil, "Player list unavailable" end
        for name, id in pairs(by_name) do
            if id then
                local found, match = pcall(lookup, name)
                if found and match == id then
                    local player = {id = id, name = name}
                    if get_appearance then
                        local ok, info = pcall(get_appearance, id)
                        if ok and type(info) == "table" then
                            player.faction_id, player.guild_tag = info.faction_id, info.guild_tag
                        end
                    end
                    players[#players + 1] = player
                end
            end
        end
        local still, current, current_id = pcall(context)
        if not still or current ~= sector or current_id ~= own then return nil, "Sector changed" end
        table.sort(players, function(a,b) return a.id < b.id end)
        return players, sector
    end

    local arm
    arm = function(ms)
        if not session.CanReportSightings() then return end
        if timer then
            if delay == 250 then return end
            cancel()
        end
        local ok, next_timer = pcall(make_timer)
        if not ok or not next_timer then return end
        timer, delay = next_timer, ms
        local armed, result = pcall(function()
            return next_timer:SetTimeout(ms, function()
                if timer ~= next_timer then return end
                timer, delay = nil, nil
                if not session.CanReportSightings() then return end
                session.SuspendSightings()
                local players, sector = observer.Scan()
                if players then
                    local alignment
                    if get_alignment then
                        local ok, value = pcall(get_alignment)
                        if ok then alignment = value end
                    end
                    session.ObserveSightings(sector, players, alignment)
                end
                if session.CanReportSightings() and not timer then arm(10000) end
            end)
        end)
        if (not armed or result == false) and timer == next_timer then cancel() end
    end
    function observer.Schedule()
        if not session.CanReportSightings() then return end
        session.SuspendSightings()
        arm(250)
    end
    observer.Reset = cancel
    return observer
end
