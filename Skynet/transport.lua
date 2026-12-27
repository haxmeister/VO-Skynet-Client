-- SkyNet's JSON message transport. TCP supplies raw bytes and our
-- U32BE framer supplies complete payloads; this layer owns message policy.
return function(TCP, json, U32BE)
    local Transport = {}

    local function is_message(value)
        return type(value) == "table" and value ~= json.null
            and value[0] == nil and type(value.action) == "string"
            and #value.action > 0
    end

    function Transport.new(callbacks)
        callbacks = callbacks or {}
        local self = {state = "disconnected"}
        local connection, generation = nil, 0

        local function current(id)
            return generation == id and self.state ~= "disconnected"
        end

        -- One terminal callback per attempt. Change state before
        -- closing the socket so late native events cannot close twice.
        local function finish(id, reason, failed)
            if not current(id) then return end
            local old = connection
            connection = nil
            self.state = "disconnected"
            generation = generation + 1
            if old then pcall(function() old:Disconnect() end) end
            if callbacks.onClose then
                pcall(callbacks.onClose, self, reason, failed)
            end
        end

        local function notify(id, name, ...)
            if not current(id) or not callbacks[name] then return end
            local ok = pcall(callbacks[name], self, ...)
            if not ok then finish(id, name .. " callback failed", true) end
        end

        function self:Connect(host, port)
            if self.state ~= "disconnected" then
                return nil, "connection already active"
            end
            generation = generation + 1
            local id = generation
            self.state = "connecting"
            local ready = false

            local function connected()
                if not current(id) or self.state ~= "connecting" then return end
                -- A socket implementation may notify synchronously
                -- during its constructor. Wait for the handle first.
                if not connection then ready = true; return end
                self.state = "connected"
                notify(id, "onConnect")
            end

            local framer = U32BE.new(json.max_bytes, function(payload)
                if not current(id) or self.state ~= "connected" then return false end
                local message, _, decode_error = json.decode(payload)
                if decode_error or not is_message(message) then
                    -- Do not log raw server messages, which may contain
                    -- private data. Stop on a broken protocol.
                    finish(id, "invalid SkyNet message", true)
                    return false
                end
                notify(id, "onMessage", message)
                return current(id) and self.state == "connected"
            end)

            local ok, handle, err = pcall(TCP.Connect, host, port, {
                mode = "raw",
                maxPendingBytes = 1048576,
                onConnect = connected,
                onError = function(reason)
                    finish(id, reason or "TCP error", true)
                end,
                onDisconnect = function(reason)
                    if current(id) and not framer:AtBoundary() then
                        finish(id, "connection ended within a frame", true)
                    else
                        finish(id, reason or "peer disconnected", false)
                    end
                end,
                onData = function(bytes)
                    if not current(id) or self.state ~= "connected" then return end
                    local fed, frame_error = framer:Feed(bytes)
                    if fed == nil then finish(id, frame_error, true) end
                end,
            })

            if not ok or not handle then
                local reason = tostring((ok and err or handle) or "connect failed")
                finish(id, reason, true)
                return nil, reason
            end
            if not current(id) then
                pcall(function() handle:Disconnect() end)
                return nil, "connection closed during startup"
            end
            connection = handle
            if ready then connected() end
            return true
        end

        -- A successful return means accepted by TCP, not delivered
        -- to the peer. Never retry a failed or ambiguous send here.
        function self:Send(message)
            if self.state ~= "connected" or not connection then
                return nil, "not connected"
            end
            if not is_message(message) then return nil, "expected a SkyNet message" end
            local ok, payload = pcall(json.encode, message)
            if not ok then return nil, tostring(payload) end
            local frame, err = U32BE.encode(payload, json.max_bytes)
            if not frame then return nil, err end
            local id = generation
            local send_ok, sent, err = pcall(function()
                return connection:Send(frame)
            end)
            if not send_ok then
                finish(id, "TCP send failed", true)
                return nil, "TCP send failed"
            end
            if not current(id) then return nil, "connection closed during send" end
            if not sent then return nil, err or "send rejected" end
            return true
        end

        function self:Disconnect()
            finish(generation, "local disconnect", false)
        end

        return self
    end

    return Transport
end
