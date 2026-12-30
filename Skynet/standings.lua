-- A complete alliance snapshot, keyed by permanent VO character ID.
-- No partial collection is visible outside this module. A fresh generation
-- invalidates any in-flight page without touching the connection.
return function(null, read_clock)
    local cache = {}
    local data, stage

    local function integer(value, min, max)
        return type(value) == "number" and value >= min and value <= max
            and value == math.floor(value)
    end
    local function vo_id(value)
        return integer(value, 1, 999999999999999)
    end
    local function object(value)
        return type(value) == "table" and value ~= null and value[0] == nil
    end
    local function revision(value)
        return integer(value, 0, 999999999999999)
    end
    local function timestamp(value)
        return integer(value, 1, 9007199254740991)
    end
    local function copy(record)
        if not record then return nil end
        return {vo_character_id = record.vo_character_id, name = record.name,
            standing = record.standing, note = record.note,
            warranty_expires_at = record.warranty_expires_at}
    end
    local function record(value)
        if not object(value) or not vo_id(value.vo_character_id)
            or type(value.name) ~= "string" or not string.find(value.name, "%S")
            or type(value.note) ~= "string" then return nil end
        local standing, expiry = value.standing, value.warranty_expires_at
        if standing == null then standing = nil
        elseif standing ~= "ally" and standing ~= "neutral" and standing ~= "kos" then
            return nil
        end
        if expiry ~= nil and not timestamp(expiry) then return nil end
        if not standing and not expiry then return nil end
        return {vo_character_id = value.vo_character_id, name = value.name,
            standing = standing, note = value.note, warranty_expires_at = expiry}
    end
    -- VO game time is in milliseconds and can reset/wrap. Anchor the
    -- server timestamp at receipt; never claim a live warranty status if
    -- the clock is unavailable or moved backwards.
    local function clock()
        local ok, value = pcall(read_clock)
        if ok and integer(value, 0, 9007199254740991) then return value end
    end

    local function estimate_time()
        if not data.anchor then return nil end
        local now = clock()
        if not now or now < data.anchor or (data.last_clock and now < data.last_clock) then
            data.anchor = nil
            return nil
        end
        data.last_clock = now
        return data.server_time + math.floor((now - data.anchor) / 1000)
    end

    local function fail(reason, state)
        stage = nil
        data = {state = state or "error", reason = reason}
        return true
    end

    function cache.Refresh()
        stage = {records = {}, count = 0, wanted = true}
        data = {state = "loading"}
        return true
    end

    function cache.Snapshot()
        return {state = data.state, reason = data.reason, alliance_id = data.alliance_id,
            revision = data.revision, count = data.count, server_time = data.server_time,
            estimated_server_time = estimate_time()}
    end

    function cache.Get(id)
        if not vo_id(id) then return nil, "Invalid VO character ID" end
        if data.state ~= "ready" then return nil, "Standings cache is " .. data.state end
        local entry = copy(data.records[id])
        if not entry then return nil end
        if entry.warranty_expires_at then
            local now = estimate_time()
            if now then
                entry.warranty_remaining_seconds = math.max(0, entry.warranty_expires_at - now)
                if entry.warranty_remaining_seconds > 0 then
                    entry.effective_standing = "protected"
                else
                    entry.effective_standing = entry.standing or "unknown"
                end
            end
        else
            entry.effective_standing = entry.standing or "unknown"
        end
        return entry
    end

    -- Claim one page. The session sends it only after other pending RPCs finish.
    function cache.NextRequest()
        if not stage or not stage.wanted then return nil end
        stage.wanted = false
        local message = {action = "standing.list"}
        if stage.after then message.after, message.revision = stage.after, stage.revision end
        return message, stage
    end

    function cache.SendFailed(token, reason)
        if stage ~= token then return false end
        return fail(reason or "Could not request standings")
    end

    function cache.Apply(token, message)
        if stage ~= token then return false end
        if message.ok == 0 or message.ok == false then
            if stage.after and message.error == "Standings changed; restart list" then
                return cache.Refresh()
            end
            if message.error == "Confirmed alliance membership required"
                or message.error == "Alliance permission required: standing_read" then
                return fail(message.error, "unavailable")
            end
            return fail("Server rejected standings request")
        end
        local rows = message.records
        if (message.ok ~= 1 and message.ok ~= true)
            or not integer(message.alliance_id, 1, 9007199254740991)
            or not revision(message.revision) or not timestamp(message.server_time)
            or type(rows) ~= "table" or rows == null
            or not integer(rows[0], 0, 16) then
            return fail("Invalid standings reply")
        end
        if stage.after and (message.alliance_id ~= stage.alliance_id
            or message.revision ~= stage.revision) then
            return fail("Standings page identity or revision changed")
        end
        local last = stage.after or 0
        for i = 1, rows[0] do
            local entry = record(rows[i])
            if not entry or entry.vo_character_id <= last then
                return fail("Invalid standings record or order")
            end
            last = entry.vo_character_id
            stage.records[last] = entry
            stage.count = stage.count + 1
        end
        local after = message.next_after
        if after ~= null and (not vo_id(after) or rows[0] ~= 16 or after ~= last) then
            return fail("Invalid standings continuation")
        end
        stage.alliance_id, stage.revision, stage.server_time =
            message.alliance_id, message.revision, message.server_time
        if after ~= null then
            stage.after, stage.wanted = after, true
            return false -- still loading; never publish partial records
        end
        data = {state = "ready", alliance_id = stage.alliance_id,
            revision = stage.revision, count = stage.count,
            server_time = stage.server_time, anchor = clock(), records = stage.records}
        stage = nil
        return true
    end

    function cache.Changed(message)
        if data.state ~= "ready" then
            -- Events while paging can make even a later page stale. Restart
            -- from the first page; the old request token cannot install data.
            return cache.Refresh()
        end
        if message.alliance_id ~= data.alliance_id or not revision(message.revision) then
            return cache.Refresh()
        end
        if message.revision <= data.revision then return false end
        if message.revision ~= data.revision + 1 or not vo_id(message.vo_character_id)
            or not timestamp(message.server_time) then return cache.Refresh() end
        local id = message.vo_character_id
        if message.record == null then
            if data.records[id] then data.count = data.count - 1 end
            data.records[id] = nil
        else
            local entry = record(message.record)
            if not entry or entry.vo_character_id ~= id then return cache.Refresh() end
            if not data.records[id] then data.count = data.count + 1 end
            data.records[id] = entry
        end
        data.revision, data.server_time, data.anchor = message.revision, message.server_time, clock()
        data.last_clock = nil
        return true
    end

    cache.Refresh()
    return cache
end
