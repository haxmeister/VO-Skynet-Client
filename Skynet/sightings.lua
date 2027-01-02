-- Recent reports are not live locations. Keep a bounded, login-scoped cache
-- and a separate set of observations waiting for the acknowledged sector.
return function(null, clock, copy_appearance, initial_state)
    local cache = {}
    local state, reason, alliance = initial_state or "loading", nil, nil
    local can_report, can_receive = false, false
    local sector, visible, sent, rows = nil, {}, {}, {}
    local max_rows, lifetime, renew = 256, 30000, 10000 -- game-clock ms
    local observed_at, received_sequence = nil, 0

    local function integer(v, min, max)
        return type(v) == "number" and v >= min and v <= max and v == math.floor(v)
    end
    local function id(v) return integer(v, 1, 999999999999999) end
    local function name(v)
        return type(v) == "string" and #v > 0 and #v <= 256 and v:find("%S")
            and not v:find("[%z\1-\31\127]")
    end
    local function flag(v) return v == 1 or v == true end
    local function boolean(v) return flag(v) or v == 0 or v == false end

    function cache.Fail(message)
        state, reason, alliance = "error", message, nil
        can_report, can_receive, visible, sent, rows = false, false, {}, {}, {}
    end

    function cache.Apply(message)
        if not flag(message.ok) then
            cache.Fail(type(message.error) == "string" and message.error or "Sighting access rejected")
            return
        end
        if not boolean(message.can_report) or not boolean(message.can_receive)
            or (message.alliance_id ~= null and not id(message.alliance_id))
            or (message.alliance_id == null and (flag(message.can_report) or flag(message.can_receive))) then
            cache.Fail("Invalid sighting access reply")
            return
        end
        state, reason = "ready", nil
        alliance = message.alliance_id
        if alliance == null then alliance = nil end
        can_report, can_receive = flag(message.can_report), flag(message.can_receive)
    end

    function cache.CanReport() return state == "ready" and can_report end

    function cache.Sector(value)
        if value == sector then return end
        sector, visible, sent, observed_at = value, {}, {}, nil
    end

    -- A new game event may invalidate queued contacts before the delayed
    -- scan. Keep deduplication state, but wait for a fresh list to send.
    function cache.Suspend() visible, observed_at = {}, nil end

    -- Replace the waiting set, not the whole cache. Never send a previously
    -- queued observation after the player leaves or the observer changes sector.
    function cache.Observe(value, players)
        if not cache.CanReport() or value ~= sector then return end
        local fresh, count = {}, 0
        for _, player in ipairs(players) do
            if count >= max_rows then break end
            if id(player.id) and name(player.name) and not fresh[player.id] then
                fresh[player.id] = copy_appearance(player, {name = player.name, vo_character_id = player.id})
                count = count + 1
            end
        end
        -- Once a contact leaves, a later encounter can be reported again.
        for key in pairs(sent) do if not fresh[key] then sent[key] = nil end end
        visible, observed_at = fresh, clock()
    end

    function cache.NextReport(acknowledged, batch)
        if not cache.CanReport() or sector ~= acknowledged or not integer(sector, 1, 2147483647) then return end
        local now = clock()
        if type(now) ~= "number" or type(observed_at) ~= "number"
            or now < observed_at or now - observed_at >= renew then return end
        local players, keys = {}, {}
        for key in pairs(visible) do keys[#keys+1] = key end
        table.sort(keys)
        for _, key in ipairs(keys) do
            if not sent[key] or now < sent[key] or now - sent[key] >= renew then
                sent[key] = now -- do not immediately retry rejected reports
                local player = visible[key]
                if not batch then
                    return copy_appearance(player, {action = "sighting.report", name = player.name,
                        vo_character_id = key, sector = sector})
                end
                players[#players+1] = player
                if #players >= 64 then break end
            end
        end
        if #players > 0 then return {action = "sighting.report_batch", sector = sector, players = players} end
    end

    local function purge(now)
        for key, row in pairs(rows) do
            if now < row.received or now - row.received >= lifetime then rows[key] = nil end
        end
    end

    function cache.Reported(message)
        if state ~= "ready" or not can_receive or message.alliance_id ~= alliance
            or not name(message.name) or not name(message.sector_name)
            or not integer(message.sector, 1, 2147483647)
            or not integer(message.reported_at, 0, 9007199254740991)
            or (message.vo_character_id ~= nil and not id(message.vo_character_id))
            or type(message.observer) ~= "table" or not id(message.observer.id)
            or not name(message.observer.name) then return end
        local now = clock()
        if type(now) ~= "number" then return end
        purge(now)
        local key = message.vo_character_id or string.lower(message.name)
        local old = rows[key]
        if old and message.reported_at < old.reported_at then return end
        -- Prefer a verified ID over legacy name-only reports with the same name.
        local legacy = string.lower(message.name)
        if message.vo_character_id then rows[legacy] = nil
        else
            for other_key, row in pairs(rows) do
                if type(other_key) == "number" and string.lower(row.name) == legacy then return end
            end
        end
        local count, oldest, oldest_key = 0, nil, nil
        for k, row in pairs(rows) do
            count = count + 1
            if not oldest or row.received < oldest then oldest, oldest_key = row.received, k end
        end
        if not old and count >= max_rows then rows[oldest_key] = nil end
        received_sequence = received_sequence + 1
        local same_player = old and message.vo_character_id and old.name == message.name
        local same_sector = old and old.sector == message.sector
        local fresh = {
            name = message.name, vo_character_id = message.vo_character_id,
            sector = message.sector, sector_name = message.sector_name, reported_at = message.reported_at,
            received = now,
            encounter_at = same_sector and old.encounter_at or message.reported_at,
            encounter_sequence = same_sector and old.encounter_sequence or received_sequence,
            sector_faction_id = integer(message.sector_faction_id, 1, 2147483647) and message.sector_faction_id
                or same_sector and old.sector_faction_id or nil,
            observer = copy_appearance(message.observer, {id = message.observer.id, name = message.observer.name}),
        }
        -- An incomplete confirmation must not erase known appearance.
        -- An explicitly empty guild tag still clears the old tag.
        if same_player then copy_appearance(old, fresh) end
        rows[key] = copy_appearance(message, fresh)
        return true
    end

    function cache.Snapshot()
        local data = {state = state, reason = reason, alliance_id = alliance,
            can_report = can_report, can_receive = can_receive, sightings = {}}
        local now = clock()
        if type(now) ~= "number" then return data end
        purge(now)
        for _, row in pairs(rows) do
            local fresh = {}
            for key, value in pairs(row) do
                if key ~= "received" and key ~= "observer" then fresh[key] = value end
            end
            fresh.observer = copy_appearance(row.observer, {id = row.observer.id, name = row.observer.name})
            fresh.age_seconds = math.floor((now - row.received) / 1000)
            data.sightings[#data.sightings + 1] = fresh
        end
        table.sort(data.sightings, function(a,b)
            return a.encounter_at > b.encounter_at
                or (a.encounter_at == b.encounter_at and a.encounter_sequence > b.encounter_sequence)
        end)
        for _, row in ipairs(data.sightings) do row.encounter_sequence = nil end
        return data
    end
    return cache
end
