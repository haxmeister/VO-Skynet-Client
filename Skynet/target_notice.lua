-- One compact, local-only notification for a confirmed player target.
-- VO may raise TARGET_CHANGED before its target info has settled. Coalesce
-- rapid changes with a short one-shot delay and at most one local retry.
return function(session, resolve_target, report, make_timer)
    local notice = {}
    local observing, timer, generation, last = false, nil, 0, nil
    local schedule

    local function cancel()
        generation = generation + 1
        local old = timer
        timer = nil
        if old then pcall(function() old:Kill() end) end
    end

    local function context()
        local preferences = session.GetRemoteSettings()
        local standings = session.GetStandings()
        if preferences.state == "ready" and not preferences.character.show_target_standing then
            last = nil
            return nil
        end
        if standings.state == "not_logged_in" or standings.state == "unavailable"
            or standings.state == "error" then last = nil end
        if preferences.state ~= "ready" or standings.state ~= "ready"
            or preferences.connection_id ~= standings.connection_id
            or preferences.character_id ~= standings.character_id then return nil end
        return standings
    end

    local function evaluate(retry)
        if not observing then return end
        local scope = context()
        if not scope then return end
        local ok, name, id = pcall(resolve_target)
        if not ok or not name or not id then
            if retry then schedule(175, false)
            else last = nil end
            return
        end

        -- Only known standings or warranties merit automatic chat output.
        -- The raw ID stays internal; a manual lookup can show more detail.
        local entry, err = session.GetStanding(id)
        if err then return end
        local message, signature
        if entry then
            if entry.effective_standing == "protected" then
                message = "PROTECTED (~" .. string.format("%.0f", entry.warranty_remaining_seconds) .. "s remaining)"
                signature = "protected:" .. tostring(entry.warranty_expires_at)
            elseif entry.effective_standing and entry.effective_standing ~= "unknown" then
                message = string.upper(entry.effective_standing)
                signature = entry.effective_standing
            elseif entry.warranty_expires_at and not entry.effective_standing then
                message = "warranty status unavailable"
                if entry.standing then message = message .. " (base " .. string.upper(entry.standing) .. ")" end
                signature = message
            end
        end
        local duplicate = last and last.id == id and last.name == name
            and last.connection == scope.connection_id and last.character == scope.character_id
            and last.alliance == scope.alliance_id and last.signature == signature
        last = {id = id, name = name, connection = scope.connection_id,
            character = scope.character_id, alliance = scope.alliance_id, signature = signature}
        if message and not duplicate then report(name .. ": " .. message) end
    end

    schedule = function(delay, retry)
        cancel()
        local token = generation
        local ok, next_timer = pcall(make_timer)
        if not ok or not next_timer then evaluate(false); return end
        timer = next_timer
        local armed, result = pcall(function()
            return next_timer:SetTimeout(delay, function()
                if token ~= generation or timer ~= next_timer then return end
                timer = nil
                evaluate(retry)
            end)
        end)
        if (not armed or result == false) and timer == next_timer then
            cancel()
            evaluate(false)
        end
    end

    function notice.TargetChanged()
        observing = true
        cancel()
        if context() then schedule(125, true) end
    end

    -- Preferences and standings can arrive after the target event. A live
    -- update to the selected player's status is shown once, not every time
    -- another member's record changes. Never read a partial/denied cache.
    function notice.StateChanged()
        if not observing then return end
        if not context() then cancel(); return end
        if not timer then schedule(125, true) end
    end

    function notice.Reset()
        observing, last = false, nil
        cancel()
    end

    return notice
end
