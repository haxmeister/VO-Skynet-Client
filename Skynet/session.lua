-- One persistent transport. All timeouts belong to a particular
-- connection or request; callbacks from old timers cannot affect new ones.
-- The wire protocol has no request IDs yet.
return function(Transport, make_timer, emit)
    local session = {}
    local active, stopped = nil, false
    local connection_id, request_id = 0, 0
    local host, port, timeout = "127.0.0.1", 6736, 10000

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

    local function snapshot(attempt, state)
        local count = 0
        if attempt then
            for _ in pairs(attempt.pending) do count = count + 1 end
        end
        return {
            state = state or (attempt and attempt.state or "disconnected"),
            connection_id = attempt and attempt.id or nil,
            host = host, port = port, pending = count,
        }
    end

    function session.Status()
        return snapshot(active)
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
        for _, request in pairs(pending) do kill(request.timer) end
        attempt.transport:Disconnect()
        local data = snapshot(attempt, "disconnected")
        data.reason, data.failed = reason, failed
        notify("STATE", data)
        for _, request in pairs(pending) do
            result(attempt, request, false, nil, reason)
        end
    end

    function session.Connect()
        if stopped then return nil, "client is shutting down" end
        if active then return nil, "connection already active" end
        local ok, timer = pcall(make_timer)
        if not ok or not timer then return nil, "cannot create connection timer" end
        connection_id = connection_id + 1
        local attempt = {
            id = connection_id, state = "connecting", pending = {}, timer = timer,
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
                    attempt.pending[action] = nil
                    kill(request.timer)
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
        local connected, err = attempt.transport:Connect(host, port)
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
    function session.Request(message, reply_action)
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
        local sent, err = attempt.transport:Send(message)
        if not sent then
            if active ~= attempt or attempt.pending[reply_action] ~= request then
                -- A synchronous terminal callback already published a result.
                return request.id
            end
            attempt.pending[reply_action] = nil
            kill(timer)
            return nil, err or "send rejected"
        end
        return request.id
    end

    return session
end
