-- Host-only TCPSocket stand-in. The callable table models VO's API;
-- its metatable is not exposed to the plugin under test.
return function()
    local sockets = {}

    local function create()
        local socket = {sent = {}, sends = {}, disconnects = 0}
        function socket:SetReadHandler(fn) self.onRead = fn end
        function socket:SetWriteHandler(fn) self.onWrite = fn end
        function socket:Connect(host, port)
            self.host, self.port = host, port
            return true
        end
        function socket:GetPeerName() return self.peer end
        function socket:GetSocketError() return self.err end
        function socket:Disconnect() self.disconnects = self.disconnects + 1 end
        function socket:Send(text)
            local sent = table.remove(self.sends, 1) or #text
            if sent > 0 then self.sent[#self.sent+1] = text:sub(1, sent) end
            return sent
        end
        function socket:Recv() return self.next_data, self.next_error end
        function socket:ready()
            self.peer = "127.0.0.1:6736"
            assert(self.onWrite)()
        end
        function socket:read(data, err)
            self.next_data, self.next_error = data, err
            assert(self.onRead)()
        end
        sockets[#sockets+1] = socket
        return socket
    end
    return setmetatable({}, {__call = create}), sockets
end
