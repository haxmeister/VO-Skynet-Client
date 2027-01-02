-- One persistent transport. All timeouts belong to a particular
-- connection or request; callbacks from old timers cannot affect new ones.
-- The wire protocol has no request IDs yet.
return function(Transport, make_timer, emit, settings, new_standings, json_null, read_clock, copy_appearance, new_presence, new_sightings, scan_identity)
    local session = {}
    local active, stopped = nil, false
    local connection_id, request_id = 0, 0
    local timeout = 10000
    local request_message, maybe_refresh, maybe_presence
    local preferences_action, preferences_reply = "settings.get", "settings.get_result"
    local standings_action, standings_reply = "standing.list", "standing.list_result"
    local presence_update, presence_update_reply = "presence.update", "presence.update_result"
    local presence_list, presence_list_reply = "presence.list", "presence.list_result"
    local presence_subscribe, presence_subscribe_reply = "presence.subscribe", "presence.subscribe_result"
    local sighting_access, sighting_access_reply = "sighting.access", "sighting.access_result"
    local sighting_report, sighting_report_reply = "sighting.report", "sighting.report_result"
    local sighting_batch, sighting_batch_reply = "sighting.report_batch", "sighting.report_batch_result"

    local scan_action, scan_reply = "asteroid.scan", "asteroid.scan_result"
    local scan_limit = 32

    local function notify(name, data)
        -- Other plugins must not be able to break the transport by throwing.
        pcall(emit, "SKYNET_CLIENT_" .. name, data)
    end

    local function kill(timer)
        if timer then pcall(function() timer:Kill() end) end
    end

    local function arm(timer, fn)
        local ok, result = pcall(function() return timer:SetTimeout(timeout, fn) end)
        return ok and result ~= false
    end

    -- Account identity belongs to a single TCP connection. Return fresh
    -- scalar-only copies so a UI cannot alter the core's identity.
    local function account_snapshot(attempt)
        local player, character = attempt and attempt.player, attempt and attempt.character
        return {
            state = attempt and attempt.account_state or "logged_out",
            connection_id = attempt and attempt.id or nil,
            player = player and {id = player.id, username = player.username} or nil,
            character = character and copy_appearance(character, {id = character.id, player_id = character.player_id,
                name = character.name, vo_character_id = character.vo_character_id}) or nil,
        }
    end

    function session.GetAccount()
        return account_snapshot(active)
    end

    local function account_changed(attempt, reason)
        local data = account_snapshot(attempt)
        data.reason = reason
        notify("ACCOUNT", data)
    end

    local function snapshot(attempt, state)
        local count = 0
        if attempt then
            for _ in pairs(attempt.pending) do count = count + 1 end
        end
        local endpoint = attempt or settings.GetServer()
        return {
            state = state or (attempt and attempt.state or "disconnected"),
            connection_id = attempt and attempt.id or nil,
            host = endpoint.host, port = endpoint.port, pending = count,
            auto_connect = settings.GetAutoConnect(),
            account_state = attempt and attempt.account_state or "logged_out",
        }
    end

    function session.Status()
        return snapshot(active)
    end

    function session.GetServer()
        return settings.GetServer()
    end

    local function settings_changed()
        local data = settings.GetServer()
        data.auto_connect = settings.GetAutoConnect()
        data.account = settings.GetAccountSettings()
        notify("SETTINGS", data)
    end

    function session.GetAutoConnect()
        return settings.GetAutoConnect()
    end

    function session.SetAutoConnect(enabled)
        if stopped then return nil, "client is shutting down" end
        local ok, err = settings.SetAutoConnect(enabled)
        if not ok then return nil, err end
        settings_changed()
        return true
    end

    function session.GetAccountSettings()
        return settings.GetAccountSettings()
    end

    local function change_account(change, ...)
        if stopped then return nil, "client is shutting down" end
        local ok, err = change(...)
        if not ok then return nil, err end
        settings_changed()
        return true
    end

    function session.SetCredentials(username, password)
        return change_account(settings.SetCredentials, username, password)
    end

    function session.ClearCredentials()
        return change_account(settings.ClearCredentials)
    end

    function session.SetAutoLogin(enabled)
        return change_account(settings.SetAutoLogin, enabled)
    end

    local function change_server(change, ...)
        if stopped then return nil, "client is shutting down" end
        if active then return nil, "Disconnect before changing server settings" end
        local ok, err = change(...)
        if not ok then return nil, err end
        settings_changed()
        return true
    end

    function session.SetServer(host, port)
        return change_server(settings.SetServer, host, port)
    end

    function session.ResetServer()
        return change_server(settings.ResetServer)
    end

    -- Remote preferences are separate from gkini and belong only to the
    -- current game login. Expose boolean copies, never credentials.
    local function remote_snapshot(attempt)
        local remote = attempt and attempt.account_state == "logged_in" and attempt.remote
        local data = {
            connection_id = attempt and attempt.id or nil,
            state = remote and remote.state or "not_logged_in",
        }
        if not remote then return data end
        data.character_id = attempt.character.id
        data.reason = remote.reason
        if remote.state == "ready" then
            data.account = {
                show_public_chat = remote.account.show_public_chat,
                show_alliance_chat = remote.account.show_alliance_chat,
            }
            data.character = {show_target_standing = remote.character.show_target_standing}
        end
        return data
    end

    function session.GetRemoteSettings()
        return remote_snapshot(active)
    end

    local function remote_changed(attempt)
        notify("REMOTE_SETTINGS", remote_snapshot(attempt))
    end

    local function clear_remote(attempt)
        local had_remote = attempt.remote ~= nil
        attempt.remote, attempt.remote_wanted = nil, false
        if had_remote then remote_changed(attempt) end
    end

    local function queue_remote(attempt)
        if active ~= attempt or attempt.account_state ~= "logged_in" then return end
        -- A notification during a read means its reply may already be stale.
        -- Keep one follow-up read, not one request per notification.
        attempt.remote_wanted = true
        if not attempt.remote or attempt.remote.state ~= "loading" then
            attempt.remote = {state = "loading"}
            remote_changed(attempt)
        end
    end

    local function preference_boolean(value)
        if value == 1 or value == true then return true end
        if value == 0 or value == false then return false end
    end

    local function apply_remote_reply(attempt, request, message)
        if attempt.account_state ~= "logged_in" or attempt.character ~= request.remote_character
            or attempt.remote_wanted then return end
        local account, character = message.account, message.character
        local public, alliance, standing
        if type(account) == "table" and type(character) == "table" then
            public = preference_boolean(account.show_public_chat)
            alliance = preference_boolean(account.show_alliance_chat)
            standing = preference_boolean(character.show_target_standing)
        end
        if (message.ok == 1 or message.ok == true) and message.character_id == attempt.character.id
            and public ~= nil and alliance ~= nil and standing ~= nil then
            attempt.remote = {
                state = "ready",
                account = {show_public_chat = public, show_alliance_chat = alliance},
                character = {show_target_standing = standing},
            }
        else
            attempt.remote = {state = "error", reason =
                (message.ok == 0 or message.ok == false) and "Server rejected settings request"
                or "Invalid settings reply"}
        end
        remote_changed(attempt)
    end

    function session.RefreshRemoteSettings()
        local attempt = active
        if not attempt or attempt.account_state ~= "logged_in" then
            return nil, "Log in to Skynet first"
        end
        queue_remote(attempt)
        maybe_refresh(attempt)
        -- The request may be queued behind another RPC.
        return true
    end

    -- Standing data lives only for the current game login. The module
    -- supplies generation tokens so invalidated pages cannot be installed.
    local function standings_snapshot(attempt)
        local cache = attempt and attempt.account_state == "logged_in" and attempt.standings
        local data = cache and cache.Snapshot() or {state = "not_logged_in"}
        data.connection_id = attempt and attempt.id or nil
        if cache then data.character_id = attempt.character.id end
        return data
    end

    function session.GetStandings()
        return standings_snapshot(active)
    end

    function session.GetStanding(vo_character_id)
        local cache = active and active.account_state == "logged_in" and active.standings
        if not cache then return nil, "Log in to Skynet first" end
        return cache.Get(vo_character_id)
    end

    local function standings_changed(attempt)
        notify("STANDINGS", standings_snapshot(attempt))
    end

    local function clear_standings(attempt)
        local had = attempt.standings ~= nil
        attempt.standings = nil
        if had then standings_changed(attempt) end
    end

    function session.RefreshStandings()
        local attempt = active
        if not attempt or attempt.account_state ~= "logged_in" or not attempt.standings then
            return nil, "Log in to Skynet first"
        end
        attempt.standings.Refresh()
        standings_changed(attempt)
        maybe_refresh(attempt)
        return true
    end

    -- Live roster subscriptions are separate from our own sector reports.
    -- Old servers do not advertise presence_live and retain manual listing.
    local function presence_snapshot(attempt)
        local logged_in = attempt and attempt.account_state == "logged_in"
        local cache = logged_in and attempt.live_presence
        local data = cache and cache.Snapshot() or {state = logged_in and "unsupported" or "not_logged_in"}
        data.connection_id = attempt and attempt.id or nil
        if logged_in then data.character_id = attempt.character.id end
        return data
    end

    function session.GetPresence()
        return presence_snapshot(active)
    end

    local function presence_changed(attempt)
        notify("PRESENCE", presence_snapshot(attempt))
    end

    local function queue_presence(attempt, retry)
        if active ~= attempt or attempt.account_state ~= "logged_in" or not attempt.presence_supported then return end
        -- Replacing the cache object invalidates any outstanding snapshot.
        attempt.live_presence = new_presence(json_null, copy_appearance, retry and "loading" or "paused")
        attempt.presence_wanted = retry
        presence_changed(attempt)
    end

    function session.RefreshPresence()
        local attempt = active
        if not attempt or attempt.account_state ~= "logged_in" then return nil, "Log in to Skynet first" end
        if not attempt.presence_supported then return nil, "Server does not support live presence" end
        queue_presence(attempt, true)
        maybe_refresh(attempt)
        return true
    end

    local function sighting_snapshot(attempt)
        local logged_in = attempt and attempt.account_state == "logged_in"
        local cache = logged_in and attempt.sightings
        local data = cache and cache.Snapshot() or {state = logged_in and "unsupported" or "not_logged_in",
            can_report = false, can_receive = false, sightings = {}}
        data.connection_id = attempt and attempt.id or nil
        if logged_in then data.character_id = attempt.character.id end
        return data
    end

    function session.GetSightings() return sighting_snapshot(active) end

    local function sighting_changed(attempt, access)
        notify(access and "SIGHTING_ACCESS" or "SIGHTINGS", sighting_snapshot(attempt))
    end

    local function queue_sightings(attempt, retry)
        if active ~= attempt or attempt.account_state ~= "logged_in" or not attempt.sighting_supported then return end
        attempt.sightings = new_sightings(json_null, read_clock, copy_appearance, retry and "loading" or "paused")
        attempt.sighting_wanted = retry
        sighting_changed(attempt, true)
    end

    function session.RefreshSightings()
        local attempt = active
        if not attempt or attempt.account_state ~= "logged_in" then return nil, "Log in to Skynet first" end
        if not attempt.sighting_supported then return nil, "Server does not support automatic sightings" end
        queue_sightings(attempt, true)
        maybe_refresh(attempt)
        return true
    end

    function session.CanReportSightings()
        return active and active.account_state == "logged_in" and active.sightings
            and active.sightings.CanReport()
    end

    function session.SuspendSightings()
        if session.CanReportSightings() then active.sightings.Suspend() end
    end

    function session.ObserveSightings(sector, players, alignment)
        local attempt = active
        if not session.CanReportSightings() or not attempt.presence
            or attempt.presence.desired ~= sector then return end
        -- The native sector affiliation may only become available after
        -- loading. Send a presence update before sightings if it changed.
        if type(alignment) == "number" and alignment >= 1 and alignment <= 2147483647
            and alignment == math.floor(alignment) and alignment ~= attempt.presence.desired_faction then
            session.UpdatePresence(sector, alignment)
        end
        attempt.sightings.Sector(sector)
        attempt.sightings.Observe(sector, players)
        maybe_refresh(attempt)
    end

    -- Do not replay scans under another login or after access changes.
    local function clear_scans(attempt, reason)
        local count = #attempt.scan_queue
        attempt.scan_queue, attempt.scan_last = {}, nil
        if reason and count > 0 then
            notify("ASTEROID_SCAN_ERROR", {reason = tostring(count) .. " queued scan(s) discarded: " .. reason})
        end
    end

    local function same_scan_identity(attempt)
        if not scan_identity or not attempt.character then return false end
        local ok, vo_id = pcall(scan_identity)
        return ok and vo_id == attempt.character.vo_character_id
    end

    function session.QueueAsteroidScan(message, signature)
        local attempt = active
        if not attempt or attempt.account_state ~= "logged_in" or not same_scan_identity(attempt) then
            return nil, "Log in as the current VO character"
        end
        if attempt.scan_last == signature then return true, "duplicate" end
        local queue = attempt.scan_queue
        -- A newer scan of a queued rock replaces the older composition.
        for i, item in ipairs(queue) do
            if item.sector == message.sector and item.object_id == message.object_id then
                queue[i] = message
                attempt.scan_last = signature
                return true, "queued"
            end
        end
        if #queue >= scan_limit then return nil, "Asteroid scan queue full; scan again" end
        queue[#queue + 1] = message
        attempt.scan_last = signature
        maybe_refresh(attempt)
        return true, "queued"
    end

    function session.GetAsteroidScanStatus()
        local attempt = active
        local last = attempt and attempt.scan_result
        return {queued = attempt and #attempt.scan_queue or 0,
            pending = attempt and attempt.pending[scan_reply] ~= nil or false,
            last_result = last and {state = last.state, sector = last.sector,
                object_id = last.object_id, scope = last.scope, reason = last.reason} or nil}
    end

    local function result(attempt, request, received, message, reason)
        if request.action == scan_action and received then
            if (message.ok == 1 or message.ok == true) then
                if message.sector ~= request.scan_sector or message.object_id ~= request.scan_object
                    or (message.scope ~= "public" and message.scope ~= "alliance") then
                    received, message, reason = false, nil, "Invalid asteroid scan reply"
                end
            elseif message.ok ~= 0 and message.ok ~= false then
                received, message, reason = false, nil, "Invalid asteroid scan reply"
            end
        end
        if request.action == scan_action then
            -- Store a scalar snapshot of the matched result. Capture status
            -- may already say "duplicate" even if the original write failed.
            local last = {sector = request.scan_sector, object_id = request.scan_object}
            if received and (message.ok == 1 or message.ok == true) then
                last.state, last.scope = "saved", message.scope
            elseif received then
                last.state = "rejected"
                last.reason = type(message.error) == "string" and message.error or "Server rejected scan"
            else
                last.state, last.reason = "unconfirmed", reason or "No valid reply"
            end
            attempt.scan_result = last
        end
        -- Presence results belong to the login that requested them. The
        -- server may finish authorizing a list after logout or a new login.
        local presence_current
        if request.presence_character then
            presence_current = active == attempt and attempt.account_state == "logged_in"
                and attempt.character == request.presence_character
            if not presence_current and received then
                received, message, reason = false, nil, "login ended"
            elseif received and request.presence_cache and attempt.live_presence ~= request.presence_cache then
                received, message, reason = false, nil, "presence access changed"
            elseif received and request.presence_sector ~= nil
                and (message.ok == 1 or message.ok == true)
                and message.sector ~= request.presence_sector then
                received, message, reason = false, nil, "invalid presence update reply"
            end
        end
        notify("REQUEST_RESULT", {
            connection_id = attempt.id,
            request_id = request.id,
            action = request.action,
            reply_action = request.reply,
            received = received,
            message = message, reason = reason, presence_current = presence_current,
        })
    end

    local function finish(attempt, reason, failed)
        if active ~= attempt then return end
        active = nil
        kill(attempt.timer)
        attempt.timer = nil
        local pending = attempt.pending
        attempt.pending = {}
        clear_scans(attempt, "connection ended")
        local had_account = attempt.account_state ~= "logged_out"
        local had_remote = attempt.remote ~= nil
        local had_standings = attempt.standings ~= nil
        local had_sightings = attempt.sighting_supported
        attempt.sightings, attempt.sighting_supported, attempt.sighting_wanted = nil, nil, false
        local had_presence = attempt.presence_supported
        attempt.live_presence, attempt.presence_supported, attempt.presence_wanted = nil, nil, false
        attempt.standings, attempt.presence = nil, nil
        attempt.remote, attempt.remote_wanted = nil, false
        attempt.account_state, attempt.player, attempt.character = "logged_out", nil, nil
        for _, request in pairs(pending) do kill(request.timer) end
        attempt.transport:Disconnect()
        local data = snapshot(attempt, "disconnected")
        data.reason, data.failed = reason, failed
        notify("STATE", data)
        if had_account then account_changed(attempt, "disconnected") end
        if had_remote then remote_changed(attempt) end
        if had_standings then standings_changed(attempt) end
        if had_presence then presence_changed(attempt) end
        if had_sightings then sighting_changed(attempt, true) end
        for _, request in pairs(pending) do
            result(attempt, request, false, nil, reason)
        end
    end

    local function positive_id(value)
        return type(value) == "number" and value >= 1
            and value <= 9007199254740991 and value == math.floor(value)
    end

    local function nonempty(value)
        return type(value) == "string" and #value > 0
    end

    -- Only matched account operations may change identity. A successful
    -- game login must return both the player and the selected character.
    local function apply_account_reply(attempt, request, message)
        if message.ok ~= 1 and message.ok ~= true
            and message.ok ~= 0 and message.ok ~= false then
            return false
        end
        local success = message.ok == 1 or message.ok == true
        if request.identity == "login" then
            if not success then
                attempt.account_state = "logged_out"
                if message.error == "Legacy character needs administrator linking" then
                    return true, "legacy character unlinked"
                elseif message.error == "VO character ID belongs to another Skynet account" then
                    return true, "VO character owned"
                elseif message.error == "Character is retired" then
                    return true, "character retired"
                end
                return true, "login rejected"
            end
            local player, character = message.player, message.character
            if type(player) ~= "table" or type(character) ~= "table"
                or not positive_id(player.id) or not nonempty(player.username)
                or not positive_id(character.id) or character.player_id ~= player.id
                or not nonempty(character.name) then
                return false
            end
            if not positive_id(character.vo_character_id)
                or character.vo_character_id ~= request.vo_character_id then
                return false, "VO character ID missing or mismatched in login reply"
            end
            attempt.player = {id = player.id, username = player.username}
            attempt.character = copy_appearance(character, {id = character.id, player_id = character.player_id,
                name = character.name, vo_character_id = character.vo_character_id})
            attempt.account_state = "logged_in"
            clear_scans(attempt)
            attempt.scan_result = nil
            -- The server starts each new game login with an unknown sector.
            attempt.presence = {reported = json_null}
            attempt.presence_supported = (message.presence_live == 1 or message.presence_live == true)
                and type(new_presence) == "function"
            attempt.sighting_supported = (message.sighting_live == 1 or message.sighting_live == true)
                and type(new_sightings) == "function"
            attempt.sighting_batch = message.sighting_batch == 1 or message.sighting_batch == true
        elseif success then
            attempt.sightings, attempt.sighting_supported, attempt.sighting_wanted = nil, nil, false
            attempt.presence = nil
            attempt.live_presence, attempt.presence_supported, attempt.presence_wanted = nil, nil, false
            attempt.account_state, attempt.player, attempt.character = "logged_out", nil, nil
            attempt.scan_result = nil
            return true, "logout complete"
        else
            attempt.account_state = "logged_in"
            return true, "logout rejected"
        end
        return true
    end

    function session.Connect()
        if stopped then return nil, "client is shutting down" end
        if active then return nil, "connection already active" end
        local ok, timer = pcall(make_timer)
        if not ok or not timer then return nil, "cannot create connection timer" end
        connection_id = connection_id + 1
        local endpoint = settings.GetServer()
        local attempt = {
            id = connection_id, state = "connecting", pending = {}, timer = timer,
            host = endpoint.host, port = endpoint.port, account_state = "logged_out",
            scan_queue = {},
        }
        attempt.transport = Transport.new({
            onConnect = function()
                if active ~= attempt or attempt.state ~= "connecting" then return end
                attempt.state = "connected"
                kill(attempt.timer)
                attempt.timer = nil
                notify("STATE", snapshot(attempt))
            end,
            onMessage = function(_, message)
                if active ~= attempt then return end
                local action = message.action
                local request = attempt.pending[action]
                if request then
                    local reason
                    if request.identity then
                        local valid
                        valid, reason = apply_account_reply(attempt, request, message)
                        if not valid then
                            finish(attempt, reason or "invalid account reply", true)
                            return
                        end
                    end
                    attempt.pending[action] = nil
                    kill(request.timer)
                    if request.identity then
                        local canceled, canceled_standings
                        if attempt.account_state == "logged_in" then
                            -- Initialize before the account event so other
                            -- plugins already see that preferences are loading.
                            attempt.remote = {state = "loading"}
                            attempt.remote_wanted = true
                            attempt.standings = new_standings(json_null, read_clock)
                            if attempt.sighting_supported then
                                attempt.sightings = new_sightings(json_null, read_clock, copy_appearance)
                                attempt.sighting_wanted = true
                            end
                            if attempt.presence_supported then
                                attempt.live_presence = new_presence(json_null, copy_appearance)
                                attempt.presence_wanted = true
                            end
                        elseif request.identity == "logout" then
                            -- The server discards outstanding identity-scoped
                            -- reads on logout. TCP orders any earlier reply
                            -- before the logout reply, so it is safe to retire
                            -- this request before another login can start.
                            canceled = attempt.pending[preferences_reply]
                            attempt.pending[preferences_reply] = nil
                            if canceled then kill(canceled.timer) end
                            canceled_standings = attempt.pending[standings_reply]
                            attempt.pending[standings_reply] = nil
                            if canceled_standings then kill(canceled_standings.timer) end
                            attempt.standings = nil
                            attempt.remote, attempt.remote_wanted = nil, false
                        end
                        account_changed(attempt, reason)
                        if active == attempt and attempt.account_state == "logged_in" then
                            remote_changed(attempt)
                            if active == attempt and attempt.account_state == "logged_in" then
                                standings_changed(attempt)
                            end
                            if active == attempt and attempt.account_state == "logged_in"
                                and attempt.presence_supported then presence_changed(attempt) end
                            if active == attempt and attempt.account_state == "logged_in"
                                and attempt.sighting_supported then sighting_changed(attempt, true) end
                        end
                        if canceled_standings then result(attempt, canceled_standings, false, nil, "logged out") end
                        if canceled then result(attempt, canceled, false, nil, "logged out") end
                    elseif request.sighting_cache then
                        if attempt.account_state == "logged_in" and attempt.sightings == request.sighting_cache then
                            if action == sighting_access_reply then
                                attempt.sightings.Apply(message)
                                sighting_changed(attempt, true)
                            elseif message.ok ~= 1 and message.ok ~= true then
                                -- Report failure is diagnostic, not a retry loop.
                                notify("SIGHTING_ERROR", {reason = message.error or "Report rejected"})
                            end
                        end
                    elseif request.presence_cache then
                        if attempt.account_state == "logged_in" and attempt.character == request.presence_character
                            and attempt.live_presence == request.presence_cache then
                            request.presence_cache.Apply(message)
                            presence_changed(attempt)
                        end
                    elseif request.presence_sector ~= nil then
                        local presence = attempt.presence
                        if presence and attempt.character == request.presence_character
                            and (message.ok == 1 or message.ok == true)
                            and message.sector == request.presence_sector then
                            presence.reported = request.presence_sector
                            presence.reported_faction = request.sector_faction_id
                        end
                    elseif request.remote_character then
                        apply_remote_reply(attempt, request, message)
                    elseif request.standing_token then
                        local cache = attempt.account_state == "logged_in" and attempt.standings
                        if cache and cache.Apply(request.standing_token, message) then
                            standings_changed(attempt)
                        end
                    end
                    result(attempt, request, true, message)
                    -- Only send a follow-up for a newer observed sector;
                    -- never immediately retry a rejected or malformed reply.
                    if request.presence_sector ~= nil and attempt.presence
                        and (attempt.character ~= request.presence_character
                            or attempt.presence.desired ~= request.presence_sector
                            or attempt.presence.desired_faction ~= request.sector_faction_id) then
                        local sent, err = maybe_presence(attempt)
                        if not sent and active == attempt then
                            notify("PRESENCE_ERROR", {connection_id = attempt.id, reason = err})
                        end
                    end
                elseif action == "sighting.invalidated" then
                    clear_scans(attempt, "access changed")
                    queue_sightings(attempt, message.retry == 1 or message.retry == true)
                elseif action == "sighting.reported" then
                    if attempt.account_state == "logged_in" and attempt.sightings
                        and attempt.sightings.Reported(message) then sighting_changed(attempt, false) end
                elseif action == "presence.invalidated" then
                    clear_scans(attempt, "access changed")
                    -- Only retry on the server's settlement notification.
                    queue_presence(attempt, message.retry == 1 or message.retry == true)
                elseif action == "presence.changed" then
                    if attempt.account_state == "logged_in" and attempt.live_presence then
                        local changed = attempt.live_presence.Changed(message)
                        if changed == false then queue_presence(attempt, true)
                        elseif changed then presence_changed(attempt) end
                    end
                elseif action == "settings.invalidated"
                    and (message.scope == "account" or message.scope == "character") then
                    clear_scans(attempt, "settings changed")
                    queue_remote(attempt)
                elseif attempt.account_state == "logged_in" and attempt.standings then
                    if action == "standing.invalidated" then
                        clear_scans(attempt, "access changed")
                        if active ~= attempt or not attempt.standings then return end
                        attempt.standings.Refresh()
                        standings_changed(attempt)
                    elseif action == "standing.changed" and attempt.standings.Changed(message) then
                        standings_changed(attempt)
                    end
                end
                -- All messages, including unsolicited updates, are events.
                notify("MESSAGE", {
                    connection_id = attempt.id, action = action, message = message,
                })
                maybe_refresh(attempt)
            end,
            onClose = function(_, reason, failed)
                finish(attempt, reason, failed)
            end,
        })
        active = attempt
        if not arm(timer, function()
            if active == attempt and attempt.state == "connecting" then
                finish(attempt, "connection timed out", true)
            end
        end) then
            active = nil
            kill(timer)
            return nil, "cannot start connection timer"
        end
        notify("STATE", snapshot(attempt))
        if active ~= attempt then return nil, "connection canceled" end
        local connected, err = attempt.transport:Connect(attempt.host, attempt.port)
        if not connected then
            finish(attempt, err or "connect failed", true)
            -- The attempt already reported its terminal state.
            return true
        end
        return true
    end

    function session.Disconnect()
        if not active then return nil, "no active connection" end
        finish(active, "local disconnect", false)
        return true
    end

    function session.Stop()
        stopped = true
        if active then finish(active, "interface unloading", false) end
    end

    -- The caller names the expected reply. Local IDs are not sent on the
    -- wire. At most one request may wait for a particular action.
    request_message = function(message, reply_action, identity, remote_character, standing_token, presence_character, presence_sector, presence_cache, sighting_cache)
        local attempt = active
        if not attempt or attempt.state ~= "connected" then
            return nil, "not connected"
        end
        if type(message) ~= "table" or type(message.action) ~= "string"
            or message.action == "" or type(reply_action) ~= "string"
            or reply_action == "" then
            return nil, "request and reply actions are required"
        end
        if attempt.pending[reply_action] then return nil, "request already pending" end
        local ok, timer = pcall(make_timer)
        if not ok or not timer then return nil, "cannot create request timer" end
        request_id = request_id + 1
        local request = {
            id = request_id, action = message.action, reply = reply_action, timer = timer,
            identity = identity, remote_character = remote_character, standing_token = standing_token,
            presence_character = presence_character, presence_sector = presence_sector,
            sector_faction_id = presence_sector ~= nil and message.sector_faction_id or nil,
            presence_cache = presence_cache, sighting_cache = sighting_cache,
            vo_character_id = identity == "login" and message.vo_character_id or nil,
            scan_sector = message.action == scan_action and message.sector or nil,
            scan_object = message.action == scan_action and message.object_id or nil,
        }
        attempt.pending[reply_action] = request
        if not arm(timer, function()
            if active == attempt and attempt.pending[reply_action] == request then
                -- A late reply could otherwise be mistaken for the next
                -- request for this action. Close, never retry automatically.
                finish(attempt, "request timed out: " .. request.action, true)
            end
        end) then
            attempt.pending[reply_action] = nil
            kill(timer)
            return nil, "cannot start request timer"
        end
        local previous_state = attempt.account_state
        if identity then
            attempt.account_state = identity == "login" and "logging_in" or "logging_out"
            account_changed(attempt)
            -- An event listener can disconnect during notification.
            if active ~= attempt or attempt.pending[reply_action] ~= request then
                return request.id
            end
            if identity == "logout" then
                clear_remote(attempt)
                if active ~= attempt or attempt.pending[reply_action] ~= request then
                    return request.id
                end
                clear_standings(attempt)
                if active ~= attempt or attempt.pending[reply_action] ~= request then
                    return request.id
                end
                if attempt.sighting_supported then
                    attempt.sightings, attempt.sighting_wanted = nil, false
                    sighting_changed(attempt, true)
                    if active ~= attempt or attempt.pending[reply_action] ~= request then return request.id end
                end
                if attempt.presence_supported then
                    attempt.live_presence, attempt.presence_wanted = nil, false
                    presence_changed(attempt)
                    if active ~= attempt or attempt.pending[reply_action] ~= request then return request.id end
                end
            end
        end
        local sent, err = attempt.transport:Send(message)
        if not sent then
            if active ~= attempt or attempt.pending[reply_action] ~= request then
                -- A synchronous terminal callback already published a result.
                return request.id
            end
            attempt.pending[reply_action] = nil
            kill(timer)
            if identity then
                attempt.account_state = previous_state
                if identity == "logout" then attempt.standings = new_standings(json_null, read_clock) end
                account_changed(attempt, "request not sent")
                if identity == "logout" and active == attempt and attempt.account_state == "logged_in" then
                    standings_changed(attempt)
                    queue_remote(attempt)
                    if attempt.presence_supported then queue_presence(attempt, true) end
                    if attempt.sighting_supported then queue_sightings(attempt, true) end
                    maybe_refresh(attempt)
                end
                return nil, "could not send account request"
            end
            return nil, err or "send rejected"
        end
        return request.id
    end

    -- Keep just the latest observed sector while a report is in flight.
    -- No polling, and no extra report for the server's initial unknown value.
    maybe_presence = function(attempt)
        if active ~= attempt or attempt.account_state ~= "logged_in" then return true end
        local presence = attempt.presence
        if not presence or presence.desired == nil
            or (presence.desired == presence.reported and presence.desired_faction == presence.reported_faction)
            or attempt.pending[presence_update_reply] then return true end
        local sector = presence.desired
        local id, err = request_message({action = presence_update, sector = sector,
            sector_faction_id = presence.desired_faction},
            presence_update_reply, nil, nil, nil, attempt.character, sector)
        if not id then return nil, err end
        return true
    end

    -- Only the core's VO event handlers call this; UI plugins may read presence.
    function session.UpdatePresence(sector, faction)
        local attempt = active
        if not attempt or attempt.account_state ~= "logged_in" or not attempt.presence then
            return nil, "Log in to Skynet first"
        end
        if sector ~= nil and (not positive_id(sector) or sector > 2147483647) then
            return nil, "Invalid sector ID"
        end
        attempt.presence.desired = sector or json_null
        attempt.presence.desired_faction = sector and positive_id(faction)
            and faction <= 2147483647 and faction or nil
        if attempt.sightings then attempt.sightings.Sector(sector) end
        return maybe_presence(attempt)
    end

    function session.ListPresence()
        local attempt = active
        if not attempt or attempt.account_state ~= "logged_in" then
            return nil, "Log in to Skynet first"
        end
        -- No alliance or character selector: the server authorizes the read.
        return request_message({action = presence_list}, presence_list_reply,
            nil, nil, nil, attempt.character)
    end

    maybe_refresh = function(attempt)
        if active ~= attempt or attempt.state ~= "connected"
            or attempt.account_state ~= "logged_in" then return end
        -- Serialize the background reads with all already-pending RPCs.
        -- Preferences first, then live presence, then one standings page.
        for _ in pairs(attempt.pending) do return end
        if attempt.remote_wanted then
            attempt.remote_wanted = false
            local id, err = request_message({action = preferences_action}, preferences_reply,
                nil, attempt.character)
            if id then return end
            if active ~= attempt or attempt.account_state ~= "logged_in" then return end
            attempt.remote = {state = "error", reason = err or "Could not request settings"}
            remote_changed(attempt)
        end
        if active ~= attempt or attempt.account_state ~= "logged_in" then return end
        for _ in pairs(attempt.pending) do return end
        if attempt.remote_wanted then return end
        if attempt.presence_wanted and attempt.live_presence then
            attempt.presence_wanted = false
            local cache = attempt.live_presence
            local id, err = request_message({action = presence_subscribe}, presence_subscribe_reply,
                nil, nil, nil, attempt.character, nil, cache)
            if id then return end
            if active ~= attempt or attempt.account_state ~= "logged_in" then return end
            if attempt.live_presence == cache then
                cache.Fail(err or "Could not subscribe to presence")
                presence_changed(attempt)
            end
        end
        if active ~= attempt or attempt.account_state ~= "logged_in" then return end
        for _ in pairs(attempt.pending) do return end
        if attempt.sighting_wanted and attempt.sightings then
            local cache = attempt.sightings
            attempt.sighting_wanted = false
            local id, err = request_message({action = sighting_access}, sighting_access_reply,
                nil, nil, nil, nil, nil, nil, cache)
            if id then return end
            if active ~= attempt or attempt.account_state ~= "logged_in" then return end
            if attempt.sightings == cache then
                cache.Fail(err or "Could not request sighting access")
                sighting_changed(attempt, true)
            end
        end
        if active ~= attempt or attempt.account_state ~= "logged_in" then return end
        for _ in pairs(attempt.pending) do return end
        if #attempt.scan_queue > 0 then
            if not same_scan_identity(attempt) then
                clear_scans(attempt, "VO character changed")
            else
                local message = table.remove(attempt.scan_queue, 1)
                local id, err = request_message(message, scan_reply)
                if id then return end
                if active ~= attempt or attempt.account_state ~= "logged_in" then return end
                attempt.scan_result = {state = "not sent", sector = message.sector,
                    object_id = message.object_id, reason = err or "Could not send scan"}
                clear_scans(attempt, "send failed")
                notify("ASTEROID_SCAN_ERROR", {reason = err or "Could not send scan"})
            end
        end
        if active ~= attempt or attempt.account_state ~= "logged_in" then return end
        for _ in pairs(attempt.pending) do return end
        -- Send only while the observed sector matches the acknowledged own
        -- location. One report at a time; newer observations replace the queue.
        if attempt.sightings and attempt.presence and attempt.presence.desired == attempt.presence.reported
            and attempt.presence.desired_faction == attempt.presence.reported_faction then
            local cache = attempt.sightings
            local message = cache.NextReport(attempt.presence.reported, attempt.sighting_batch)
            if message then
                local id, err = request_message(message, message.action == sighting_batch and sighting_batch_reply or sighting_report_reply,
                    nil, nil, nil, nil, nil, nil, cache)
                if id then return end
                if active ~= attempt or attempt.account_state ~= "logged_in" then return end
                notify("SIGHTING_ERROR", {reason = err or "Could not send sighting"})
            end
        end
        if active ~= attempt or attempt.account_state ~= "logged_in" then return end
        for _ in pairs(attempt.pending) do return end
        local cache = attempt.standings
        if not cache then return end
        local message, token = cache.NextRequest()
        if not message then return end
        local id, err = request_message(message, standings_reply, nil, nil, token)
        if not id and active == attempt and attempt.account_state == "logged_in"
            and attempt.standings == cache and cache.SendFailed(token, err) then
            standings_changed(attempt)
        end
    end

    local identity_actions = {
        ["account.login"] = true, ["account.logout"] = true,
        ["account.register"] = true, ["account.character_select"] = true,
    }
    local identity_replies = {
        ["account.login_result"] = true, ["account.logout_result"] = true,
        ["account.register_result"] = true, ["account.character_select_result"] = true,
    }

    function session.Request(message, reply_action)
        if (type(message) == "table" and message.action == scan_action) or reply_action == scan_reply then
            return nil, "Asteroid scans are captured by the game"
        end
        if (type(message) == "table" and identity_actions[message.action])
            or (type(reply_action) == "string" and identity_replies[reply_action]) then
            return nil, "Use the game account API for identity operations"
        end
        if (type(message) == "table" and message.action == preferences_action)
            or reply_action == preferences_reply or reply_action == "settings.invalidated" then
            return nil, "Use the remote settings API"
        end
        if (type(message) == "table" and message.action == standings_action)
            or reply_action == standings_reply or reply_action == "standing.changed"
            or reply_action == "standing.invalidated" then
            return nil, "Use the standings cache API"
        end
        if (type(message) == "table" and (message.action == presence_update or message.action == presence_list
                or message.action == presence_subscribe))
            or reply_action == presence_update_reply or reply_action == presence_list_reply
            or reply_action == presence_subscribe_reply or reply_action == "presence.changed"
            or reply_action == "presence.invalidated" then
            return nil, "Use the presence API"
        end
        if (type(message) == "table" and (message.action == sighting_access or message.action == sighting_report or message.action == sighting_batch))
            or reply_action == sighting_access_reply or reply_action == sighting_report_reply or reply_action == sighting_batch_reply
            or reply_action == "sighting.invalidated" or reply_action == "sighting.reported" then
            return nil, "Use the sightings API"
        end
        if type(message) == "table" and (message.action == "settings.set"
            or message.action == "private.settings.set") then
            return nil, "Change remote settings on the website"
        end
        return request_message(message, reply_action)
    end

    -- Use the server's existing chat RPC. Never claim a sender or
    -- alliance ID: the server uses the authenticated character.
    function session.SendChat(channel, text)
        local attempt = active
        if not attempt or attempt.state ~= "connected" then return nil, "not connected" end
        if attempt.account_state ~= "logged_in" then return nil, "Log in to Skynet first" end
        if channel ~= "public" and channel ~= "alliance" then return nil, "Invalid chat channel" end
        if type(text) ~= "string" or not string.find(text, "%S") or string.find(text, "%c")
            or #text > 2048 then return nil, "Chat must be 1-512 characters on one line" end
        -- Count UTF-8 code points without requiring a Lua utf8 library.
        -- The encoder and server validate UTF-8 and the full wire policy.
        local _, continuations = string.gsub(text, "[\128-\191]", "")
        if #text - continuations > 512 then return nil, "Chat must be 1-512 characters on one line" end
        return request_message({action = "chat.send", channel = channel, text = text}, "chat.send_result")
    end

    function session.Login(username, password, character_name, vo_character_id, character_appearance)
        local attempt = active
        if not attempt or attempt.state ~= "connected" then return nil, "not connected" end
        if attempt.account_state ~= "logged_out" then
            return nil, "Already logged in or an account request is pending"
        end
        -- The selected server enforces website-managed login on public listeners.
        -- Only game credentials belong on this unencrypted connection.
        if type(username) ~= "string" or #username < 3 or #username > 32
            or string.find(username, "[^A-Za-z0-9_]") then
            return nil, "Use a 3-32 character game username"
        end
        if not nonempty(password) or #password > 1024 then
            return nil, "Enter a game password"
        end
        if not nonempty(character_name) then return nil, "Current game character unavailable" end
        if not positive_id(vo_character_id) or vo_character_id > 999999999999999 then
            return nil, "Current game character unavailable"
        end
        return request_message(copy_appearance(character_appearance, {
            action = "account.login", username = username, password = password,
            character_name = character_name, vo_character_id = vo_character_id,
        }), "account.login_result", "login")
    end

    function session.Logout()
        local attempt = active
        if not attempt or attempt.state ~= "connected" then return nil, "not connected" end
        if attempt.account_state ~= "logged_in" then
            return nil, "Not logged in or an account request is pending"
        end
        if attempt.pending[scan_reply] then return nil, "Wait for the asteroid scan result before logging out" end
        clear_scans(attempt, "logging out")
        if active ~= attempt or attempt.account_state ~= "logged_in" then
            return nil, "Login ended"
        end
        if attempt.pending[scan_reply] then return nil, "Wait for the asteroid scan result before logging out" end
        return request_message({action = "account.logout"}, "account.logout_result", "logout")
    end

    return session
end
