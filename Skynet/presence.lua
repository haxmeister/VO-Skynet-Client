-- A live alliance roster, independent of the game UI. Only the current
-- subscription may install a snapshot; deltas must be consecutive.
return function(null, copy_appearance, initial_state)
    local cache = {}
    local state, reason = initial_state or "loading", nil
    local alliance, revision, rows

    local function integer(value, low, high)
        return type(value) == "number" and value >= low and value <= high
            and value == math.floor(value)
    end

    local function id(value)
        return integer(value, 1, 9007199254740991)
    end

    local function nonempty(value)
        return type(value) == "string" and value ~= ""
    end

    -- Never retain server or UI-owned tables. Unknown fields are ignored;
    -- a JSON null becomes a missing Lua field in snapshots.
    local function copy_row(row)
        if type(row) ~= "table" or row == null or not id(row.id) or not nonempty(row.name)
            or (row.sector ~= null and not integer(row.sector, 1, 2147483647))
            or (row.updated_at ~= null and not integer(row.updated_at, 0, 9007199254740991)) then
            return
        end
        local result = {id = row.id, name = row.name}
        if row.updated_at ~= null then result.updated_at = row.updated_at end
        if row.sector ~= null then
            if not nonempty(row.sector_name) or not id(row.system_id) or not nonempty(row.system_name) then return end
            result.sector, result.sector_name = row.sector, row.sector_name
            result.system_id, result.system_name = row.system_id, row.system_name
            if integer(row.sector_faction_id, 1, 2147483647) then
                result.sector_faction_id = row.sector_faction_id
            end
        end
        return copy_appearance(row, result)
    end

    function cache.Fail(message)
        state, reason, alliance, revision, rows = "error", message, nil, nil, nil
    end

    function cache.Apply(message)
        if message.ok ~= 1 and message.ok ~= true then
            cache.Fail(type(message.error) == "string" and message.error or "Presence request rejected")
            return
        end
        local characters = message.characters
        if not id(message.alliance_id) or not integer(message.revision, 0, 9007199254740991)
            or type(characters) ~= "table" or not integer(characters[0], 0, 65536) then
            cache.Fail("Invalid presence snapshot")
            return
        end
        local fresh = {}
        for i = 1, characters[0] do
            local row = copy_row(characters[i])
            if not row or fresh[row.id] then cache.Fail("Invalid presence snapshot"); return end
            fresh[row.id] = row
        end
        alliance, revision, rows = message.alliance_id, message.revision, fresh
        state, reason = "ready", nil
    end

    -- nil means ignore (not ready or a duplicate); false means resubscribe.
    function cache.Changed(message)
        if state ~= "ready" then return nil end
        if message.alliance_id ~= alliance or not integer(message.revision, 0, 9007199254740991) then return false end
        if message.revision <= revision then return nil end
        if message.revision ~= revision + 1 or not id(message.character_id) then return false end
        local row
        if message.character ~= null then
            row = copy_row(message.character)
            if not row or row.id ~= message.character_id then return false end
        end
        rows[message.character_id] = row
        revision = message.revision
        return true
    end

    function cache.Snapshot()
        local data = {state = state, reason = reason}
        if state ~= "ready" then return data end
        data.alliance_id, data.revision, data.characters = alliance, revision, {}
        for _, row in pairs(rows) do
            local fresh = {}
            for key, value in pairs(row) do fresh[key] = value end
            data.characters[#data.characters + 1] = fresh
        end
        table.sort(data.characters, function(a, b)
            local an, bn = string.lower(a.name), string.lower(b.name)
            return an < bn or (an == bn and a.id < b.id)
        end)
        return data
    end
    return cache
end
