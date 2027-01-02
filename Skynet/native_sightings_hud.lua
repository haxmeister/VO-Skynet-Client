-- Same passive widget builder as alliance presence, with a shared
-- bottom-center placement and a timer only while active sightings are displayed.
return function(new_panel, session, in_game, character_label, remote_appearance, get_faction, make_timer, local_sector_faction, displayed_locations)
    local function rows(snapshot, clean, limit, neutral)
        local lines, count = {}, 0
        local duplicates = displayed_locations and displayed_locations() or {}
        local account = session.GetAccount and session.GetAccount()
        local own = account and account.state == "logged_in" and account.character
        local own_name = own and type(own.name) == "string" and string.lower(own.name)
        local own_id = own and own.vo_character_id
        local filtered = {}
        for _, row in ipairs(snapshot.sightings) do
            local name = string.lower(row.name)
            -- The presence row ID is a Skynet ID, not a VO ID. Use the
            -- actual game identity for self and the displayed game names
            -- for presence duplicates. Legacy sightings lack a VO ID.
            local self_sighting
            if own_id and row.vo_character_id then
                self_sighting = own_id == row.vo_character_id
            else
                self_sighting = own_name == name
            end
            if not self_sighting and not duplicates[name] then
                filtered[#filtered+1] = row
            end
        end
        count = #filtered
        -- A sighting can come from an older client without sector
        -- metadata. Use a confirmed live alliance sector if unambiguous.
        local sector_factions = {}
        local presence = session.GetPresence and session.GetPresence()
        if presence and presence.state == "ready" then
            for _, player in ipairs(presence.characters or {}) do
                if player.sector and player.sector_faction_id then
                    local old = sector_factions[player.sector]
                    if old == nil then sector_factions[player.sector] = player.sector_faction_id
                    elseif old ~= player.sector_faction_id then sector_factions[player.sector] = false end
                end
            end
        end
        for i = 1, math.min(count, limit) do
            local row = filtered[i]
            local label, color = character_label(clean(row.name, 32), remote_appearance(row), neutral)
            local faction = row.sector_faction_id
                or (local_sector_faction and local_sector_faction(row.sector))
                or sector_factions[row.sector]
            local info = get_faction(faction)
            local sector, sector_color = character_label(clean(row.sector_name, 28), info, neutral)
            local standing = row.vo_character_id and session.GetStanding(row.vo_character_id)
            local suffix = ""
            if standing and standing.standing == "kos" then suffix = " \127FF5555KOS" .. neutral
            elseif standing and standing.standing == "ally" then suffix = " \12766FF88ALLY" .. neutral end
            lines[i] = color .. label .. neutral .. " - " .. sector_color .. sector .. neutral
                .. " (" .. row.age_seconds .. "s)" .. suffix
        end
        if count == 0 then lines[1] = "No recent sightings" end
        if count > limit then lines[#lines+1] = "+ " .. (count-limit) .. " more  (/skynet sightings)" end
        return {"SKYNET | SIGHTINGS (" .. count .. ")", table.concat(lines, "\n")}, count
    end
    return new_panel(session, in_game, character_label, remote_appearance, get_faction, {
        kind="sightings", snapshot=session.GetSightings, make_timer=make_timer,
        ready=function(data) return data.can_receive and type(data.sightings) == "table" end,
        rows=rows,
    })
end
