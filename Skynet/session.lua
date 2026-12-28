-- One persistent transport. All timeouts belong to a particular
-- connection or request; callbacks from old timers cannot affect new ones.
-- The wire protocol has no request IDs yet.
return function(Transport, make_timer, emit, settings)
    local session = {}
    local active, stopped = nil, false
    local connection_id, request_id = 0, 0
    local timeout = 10000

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
            character = character and {id = character.id, player_id = character.player_id,
                name = character.name} or nil,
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

    local function result(attempt, request, received, message, reason)
        notify("REQUEST_RESULT", {
            connection_id = attempt.id,
            request_id = request.id,
            action = request.action,
            reply_action = request.reply,
            received = received,
            message = message, reason = reason,
        })
    end

    local function finish(attempt, reason, failed)
        if active ~= attempt then return end
        active = nil
        kill(attempt.timer)
        attempt.timer = nil
        local pending = attempt.pending
        attempt.pending = {}
        local had_account = attempt.account_state ~= "logged_out"
        attempt.account_state, attempt.player, attempt.character = "logged_out", nil, nil
        for _, request in pairs(pending) do kill(request.timer) end
        attempt.transport:Disconnect()
        local data = snapshot(attempt, "disconnected")
        data.reason, data.failed = reason, failed
        notify("STATE", data)
        if had_account then account_changed(attempt, "disconnected") end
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
                return true, "login rejected"
            end
            local player, character = message.player, message.character
            if type(player) ~= "table" or type(character) ~= "table"
                or not positive_id(player.id) or not nonempty(player.username)
                or not positive_id(character.id) or character.player_id ~= player.id
                or not nonempty(character.name) then
                return false
            end
            attempt.player = {id = player.id, username = player.username}
            attempt.character = {id = character.id, player_id = character.player_id,
                name = character.name}
            attempt.account_state = "logged_in"
        elseif success then
            attempt.account_state, attempt.player, attempt.character = "logged_out", nil, nil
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
                            finish(attempt, "invalid account reply", true)
                            return
                        end
                    end
                    attempt.pending[action] = nil
                    kill(request.timer)
                    if request.identity then account_changed(attempt, reason) end
                    result(attempt, request, true, message)
                end
                -- All messages, including unsolicited updates, are events.
                notify("MESSAGE", {
                    connection_id = attempt.id, action = action, message = message,
                })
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
    local function request_message(message, reply_action, identity)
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
            identity = identity,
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
                account_changed(attempt, "request not sent")
                return nil, "could not send account request"
            end
            return nil, err or "send rejected"
        end
        return request.id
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
        if (type(message) == "table" and identity_actions[message.action])
            or (type(reply_action) == "string" and identity_replies[reply_action]) then
            return nil, "Use the game account API for identity operations"
        end
        return request_message(message, reply_action)
    end

    function session.Login(username, password, character_name)
        local attempt = active
        if not attempt or attempt.state ~= "connected" then return nil, "not connected" end
        if attempt.account_state ~= "logged_out" then
            return nil, "Already logged in or an account request is pending"
        end
        -- The server only permits development game login on loopback.
        -- Never send a password to a remote plain-TCP endpoint in this step.
        if attempt.host ~= "127.0.0.1" and string.lower(attempt.host) ~= "localhost" then
            return nil, "Game login is local-only during development"
        end
        if type(username) ~= "string" or #username < 3 or #username > 32
            or string.find(username, "[^A-Za-z0-9_]") then
            return nil, "Use a 3-32 character game username"
        end
        if not nonempty(password) or #password > 1024 then
            return nil, "Enter a game password"
        end
        if not nonempty(character_name) then return nil, "Current game character unavailable" end
        return request_message({
            action = "account.login", username = username, password = password,
            character_name = character_name,
        }, "account.login_result", "login")
    end

    function session.Logout()
        local attempt = active
        if not attempt or attempt.state ~= "connected" then return nil, "not connected" end
        if attempt.account_state ~= "logged_in" then
            return nil, "Not logged in or an account request is pending"
        end
        return request_message({action = "account.logout"}, "account.logout_result", "logout")
    end

    return session
end
