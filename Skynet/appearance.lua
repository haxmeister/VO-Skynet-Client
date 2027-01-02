-- Use the game's own faction palette. All native calls are optional:
-- VO can return no data for a player outside the local radar list.
local appearance = {}

local function valid_id(id)
    return type(id) == "number" and id >= 1 and id <= 999999999999999
        and id == math.floor(id)
end

function appearance.GetFaction(id)
    if not valid_id(id) then return nil end
    local info = {faction_id = id}
    local ok, color = pcall(function() return rgbtohex(FactionColor_RGB[id]) end)
    if ok and type(color) == "string" then
        local hex = string.match(color, "^\127(%x%x%x%x%x%x)$")
        if hex then info.faction_color = string.upper(hex) end
    end
    local named, name = pcall(function() return FactionName[id] end)
    if named and type(name) == "string" and name ~= "" then info.faction_name = name end
    return info
end

function appearance.GetCharacter(id)
    if not valid_id(id) then return nil, "Invalid VO character ID" end
    local own, own_id = pcall(function() return GetCharacterID() end)
    local self_character = own and own_id == id

    -- VO's no-argument calls read the current character rather than
    -- depending on its entry in the radar list. Keep the ID lookup as
    -- a fallback; other players always use their confirmed ID.
    local ok, faction
    if self_character then
        ok, faction = pcall(function() return tonumber((GetPlayerFaction())) end)
    end
    if not ok or not valid_id(faction) then
        ok, faction = pcall(function() return tonumber((GetPlayerFaction(id))) end)
    end
    local info = ok and appearance.GetFaction(faction) or {}

    local got_guild, tag
    if self_character then
        got_guild, tag = pcall(function() return GetGuildTag() end)
    end
    if not got_guild or tag == nil or tag == "" then
        local found, by_id = pcall(function() return GetGuildTag(id) end)
        if found and by_id ~= nil then
            got_guild, tag = true, by_id
        elseif not got_guild then
            got_guild, tag = found, by_id
        end
    end
    -- A ready current character with no guild has an explicitly empty
    -- tag. Do not clear a known guild from an early, incomplete login.
    if self_character and got_guild and tag == nil and info.faction_id then tag = "" end
    if self_character and tag == "" and not info.faction_id then tag = nil end
    if got_guild and type(tag) == "string" and #tag <= 32
        and not string.find(tag, "[%z\1-\31\127%[%]]") then
        info.guild_tag = tag
    end
    return info
end

-- Sanitize the portable fields accepted from a server login or sent
-- to the server. No arbitrary RGB strings travel on the wire.
function appearance.CopyFields(from, into)
    if type(from) ~= "table" then return into end
    local faction, tag = from.faction_id, from.guild_tag
    if faction == 1 or faction == 2 or faction == 3 then into.faction_id = faction end
    if type(tag) == "string" and #tag <= 32
        and not string.find(tag, "[%z\1-\31\127%[%]]") then
        into.guild_tag = tag
    end
    return into
end

return appearance
