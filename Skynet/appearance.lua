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
    local ok, faction = pcall(function() return GetPlayerFaction(id) end)
    local info = ok and appearance.GetFaction(faction) or {}
    local got_guild, tag = pcall(function() return GetGuildTag(id) end)
    -- For the current character, a successful nil tag means no guild.
    -- For a remote player, nil may mean the information is not available.
    if got_guild and tag == nil then
        local own, own_id = pcall(function() return GetCharacterID() end)
        if own and own_id == id then tag = "" end
    end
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
