-- Local-only intelligence for a confirmed player target.
-- VO may raise TARGET_CHANGED before target info has settled. Coalesce
-- rapid changes with a short one-shot delay and at most one local retry.
-- A live native HUD label replaces automatic chat when available.
return function(session, resolve_target, report, make_timer, hud)
    local notice = {}
    local observing, settled, timer, timer_kind, generation, last = false, false, nil, nil, 0, nil
    local schedule, evaluate

    local function cancel()
        generation = generation + 1
        local old = timer
        timer, timer_kind = nil, nil
        if old then pcall(function() old:Kill() end) end
    end

    local function hide()
        if hud then pcall(hud.Hide) end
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

    local function duration(seconds)
        local total = math.floor(seconds)
        local hours = math.floor(total / 3600)
        if hours >= 24 then
            return string.format("%.0fd %02.0fh %02.0fm", math.floor(hours / 24),
                hours % 24, math.floor(total / 60) % 60)
        end
        return string.format("%02d:%02d:%02d", hours, math.floor(total / 60) % 60, total % 60)
    end

    schedule = function(delay, retry, purpose)
        cancel()
        local token = generation
        local ok, next_timer = pcall(make_timer)
        if not ok or not next_timer then return false end
        timer, timer_kind = next_timer, purpose
        local armed, result = pcall(function()
            return next_timer:SetTimeout(delay, function()
                if token ~= generation or timer ~= next_timer then return end
                timer, timer_kind = nil, nil
                evaluate(retry)
            end)
        end)
        if (not armed or result == false) and timer == next_timer then
            cancel()
            return false
        end
        return true
    end

    evaluate = function(retry)
        if not observing then return end
        local scope = context()
        if not scope then hide(); return end
        local ok, name, id = pcall(resolve_target)
        if not ok or not name or not id then
            settled = false
            hide()
            if retry and schedule(175, false, "settle") then return end
            last = nil
            return
        end

        settled = true
        -- Only known standings or warranties merit automatic output.
        -- Never display raw IDs or notes in the native target panel.
        local entry, err = session.GetStanding(id)
        if err then hide(); return end
        local message, signature, hud_text, standing
        if entry then
            if entry.effective_standing == "protected" then
                message = "PROTECTED (~" .. string.format("%.0f", entry.warranty_remaining_seconds) .. "s remaining)"
                signature = "protected:" .. tostring(entry.warranty_expires_at)
                hud_text, standing = "Warranty " .. duration(entry.warranty_remaining_seconds), "protected"
            elseif entry.effective_standing and entry.effective_standing ~= "unknown" then
                message = string.upper(entry.effective_standing)
                signature = entry.effective_standing
                hud_text, standing = message, entry.effective_standing
            elseif entry.warranty_expires_at and not entry.effective_standing then
                message = "warranty status unavailable"
                if entry.standing then message = message .. " (base " .. string.upper(entry.standing) .. ")" end
                signature = message
            end
        end

        local duplicate = last and last.id == id and last.name == name
            and last.connection == scope.connection_id and last.character == scope.character_id
            and last.alliance == scope.alliance_id and last.signature == signature
        local surface = "chat"
        if hud and hud_text then
            local shown, result = pcall(hud.Show, hud_text, standing)
            if shown and result == true then
                surface = "hud"
                -- One local timer only while displaying an active warranty.
                -- If it cannot arm, do not leave a stale protection label.
                if standing == "protected" and not schedule(1000, false, "warranty") then
                    hide()
                    surface = "chat"
                end
            else
                hide()
            end
        else
            hide()
        end
        if surface == "chat" and message and (not duplicate or last.surface == "hud") then
            report(name, id, message)
        end
        last = {id = id, name = name, connection = scope.connection_id,
            character = scope.character_id, alliance = scope.alliance_id, signature = signature,
            surface = surface}
    end

    function notice.TargetChanged()
        observing, settled = true, false
        cancel()
        hide()
        if context() and not schedule(125, true, "settle") then evaluate(false) end
    end

    -- Preferences and standings may arrive after a target event. Never
    -- show private intel from an incomplete or unauthorized cache. If a
    -- HUD is already showing, update it immediately on cache changes
    -- rather than waiting for a warranty tick or flashing on each update.
    function notice.StateChanged()
        if not observing then return end
        if not context() then cancel(); hide(); return end
        if timer_kind == "settle" then return end
        if settled and last and last.surface == "hud" then
            cancel()
            evaluate(false)
        elseif not timer and not schedule(125, true, "settle") then
            evaluate(false)
        end
    end

    function notice.Reset()
        observing, settled, last = false, false, nil
        cancel()
        hide()
    end

    function notice.Stop()
        notice.Reset()
        if hud then pcall(hud.Stop) end
    end

    return notice
end
