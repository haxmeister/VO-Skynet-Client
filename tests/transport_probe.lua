-- Exercise the actual bundled TCP and JSON modules in a restricted host
-- simulation of VO. No real network socket is opened.
local restricted = assert(dofile("tests/restricted_loader.lua"))
local make_socket = assert(dofile("tests/mock_tcp_socket.lua"))
local socket_api, sockets = make_socket()
local load = restricted({TCPSocket = socket_api, assert = assert,
    log_print = function(s) error("unexpected TCP log: " .. s) end})
local TCP = load("TCP/client.lua")
local json = load("JSON/lunajson/adapter.lua")(
    load("JSON/lunajson/decoder.lua"), load("JSON/lunajson/encoder.lua"))
local U32BE = load("Skynet/u32be.lua")
local frame_result = load("tests/frame_probe.lua").run(U32BE, print)
assert(frame_result.failed == 0, "U32BE framing checks failed")
local Transport = load("Skynet/transport.lua")(TCP, json, U32BE)
-- Independent wire builder for tests; the largest test length is 65537.
local function header(n)
    return string.char(0, math.floor(n / 65536), math.floor(n / 256) % 256, n % 256)
end
local function wire(payload) return header(#payload) .. payload end
local ping_wire = wire('{"action":"system.ping"}')
local passed = 0
local function check(name, fn)
    local ok, err = pcall(fn)
    if not ok then error(name .. ": " .. tostring(err)) end
    passed = passed + 1
end

local function open(callbacks)
    local events = {messages = {}, close = {}, connected = 0}
    local t = Transport.new(callbacks or {
        onConnect = function() events.connected = events.connected + 1 end,
        onMessage = function(_, msg) events.messages[#events.messages+1] = msg end,
        onClose = function(_, reason, failed)
            events.close[#events.close+1] = {reason, failed}
        end,
    })
    assert(t:Connect("127.0.0.1", 6736))
    return t, sockets[#sockets], events
end

check("fragmented and combined messages, line escapes", function()
    local t, s, e = open()
    assert(t.state == "connecting" and not t:Send({action="system.ping"}))
    assert(not t:Connect("127.0.0.1", 6736))
    s:ready()
    assert(t.state == "connected" and e.connected == 1)
    assert(t:Send({action="system.ping"}))
    assert(table.concat(s.sent) == ping_wire)
    local pong = wire('{"action":"system.pong"}')
    local third = wire('{"action":"third"}')
    s:read(pong:sub(1,2))
    assert(#e.messages == 0)
    s:read(pong:sub(3,10))
    assert(#e.messages == 0)
    s:read(pong:sub(11) .. wire('{"action":"test","text":"a\\nb"}') .. third:sub(1,7))
    assert(#e.messages == 2 and e.messages[1].action == "system.pong"
        and e.messages[2].text == "a\nb")
    s:read(third:sub(8))
    assert(#e.messages == 3 and e.messages[3].action == "third")
    t:Disconnect()
    assert(t.state == "disconnected" and #e.close == 1 and not e.close[1][2])
end)

check("outgoing envelope and exact frame boundary", function()
    local t, s = open()
    s:ready()
    assert(not t:Send({}) and not t:Send({action=""}))
    assert(not t:Send({action=3}) and not t:Send("system.ping"))
    assert(not t:Send({action="x", [1]=1}))
    assert(not t:Send({action="x", text=string.char(255)}))
    assert(#s.sent == 0)
    local fixed = #json.encode({action="x", text=""})
    local large = string.rep("x", json.max_bytes - fixed)
    assert(t:Send({action="x", text=large}))
    -- TCP write budget is 64 KiB; the last four bytes remain queued.
    assert(s.onWrite); s.onWrite()
    local wire = table.concat(s.sent)
    assert(#wire == json.max_bytes+4 and wire:sub(1,4) == header(json.max_bytes))
    assert(not t:Send({action="x", text=large.."x"}))
    assert(table.concat(s.sent) == wire)
    t:Disconnect()
end)

check("incoming exact limit and partial overflow", function()
    local t, s, e = open()
    s:ready()
    local prefix, suffix = '{"action":"x","text":"', '"}'
    local large = string.rep("a", json.max_bytes - #prefix - #suffix)
    local packet = wire(prefix..large..suffix)
    s:read(packet:sub(1,-2))
    assert(#e.messages == 0 and t.state == "connected")
    s:read(packet:sub(-1))
    assert(#e.messages == 1 and e.messages[1].text == large)
    s:read(header(json.max_bytes + 1):sub(1,3))
    assert(t.state == "connected")
    s:read(header(json.max_bytes + 1):sub(4))
    assert(t.state == "disconnected" and #e.close == 1 and e.close[1][2])
end)

check("oversized complete frame", function()
    local t, s, e = open()
    s:ready()
    s:read(header(json.max_bytes + 1) .. string.rep("x", json.max_bytes + 1))
    assert(t.state == "disconnected" and #e.messages == 0
        and #e.close == 1 and e.close[1][2])
end)

check("bad inbound envelope closes once and blocks later frames", function()
    local bad = {"", "[]", "null", "false", "{}", '{"action":""}',
        '{"action":1}', '{"action":"x","action":"y"}',
        '{"action":"x","text":"'..string.char(255)..'"}', "garbage"}
    for _, input in ipairs(bad) do
        local t, s, e = open()
        s:ready()
        s:read(wire(input) .. wire('{"action":"later"}'))
        assert(t.state == "disconnected" and #e.messages == 0 and #e.close == 1)
        assert(e.close[1][1] == "invalid SkyNet message" and e.close[1][2])
    end
end)

check("partial write and would block preserve bytes", function()
    local t, s = open()
    s:ready()
    s.sends = {2, -1}
    s.err = 11
    assert(t:Send({action="system.ping"}))
    assert(#table.concat(s.sent) == 2)
    s.onWrite()
    assert(#table.concat(s.sent) == 2)
    s.onWrite()
    assert(table.concat(s.sent) == ping_wire)
    t:Disconnect()
end)

check("failed send and stale callbacks close only once", function()
    local t, s, e = open()
    s:ready()
    local old_read = s.onRead
    s.sends, s.err = {-1}, "broken pipe"
    assert(not t:Send({action="system.ping"}))
    assert(t.state == "disconnected" and #e.close == 1 and e.close[1][2])
    assert(t:Connect("127.0.0.1", 6736))
    local next_socket = sockets[#sockets]
    old_read()
    assert(t.state == "connecting")
    next_socket:ready()
    assert(t.state == "connected")
    next_socket:read(nil, 0)
    assert(t.state == "disconnected" and #e.close == 2 and not e.close[2][2])
end)

check("connection refusal and cancellation", function()
    local t, s, e = open()
    s.err = "connection refused"
    s.onWrite()
    assert(t.state == "disconnected" and #e.close == 1 and e.close[1][2])
    assert(t:Connect("127.0.0.1", 6736))
    local next_socket = sockets[#sockets]
    local stale = next_socket.onWrite
    t:Disconnect()
    stale()
    assert(t.state == "disconnected" and #e.close == 2 and not e.close[2][2])
end)

check("message callback exception stops transport", function()
    local closed = 0
    local t, s = open({
        onMessage = function() error("expected test error") end,
        onClose = function(_, reason, failed)
            assert(reason == "onMessage callback failed" and failed)
            closed = closed + 1
        end,
    })
    s:ready()
    s:read(wire('{"action":"x"}'))
    assert(t.state == "disconnected" and closed == 1)
end)

check("output queue bound and recovery", function()
    local t, s = open()
    s:ready()
    local fixed = #json.encode({action="x", text=""})
    local msg = {action="x", text=string.rep("a", json.max_bytes-fixed)}
    -- Block all native writes until the queue reaches its limit.
    s.err = 11
    for i = 1, 20 do s.sends[i] = -1 end
    for i = 1, 15 do assert(t:Send(msg)) end
    local sent, err = t:Send(msg)
    assert(not sent and err == "outgoing buffer is full")
    assert(t.state == "connected")
    s.sends = {}
    for i = 1, 20 do if s.onWrite then s.onWrite() end end
    assert(#table.concat(s.sent) == 15*(json.max_bytes+4))
    assert(t:Send({action="system.ping"}))
    t:Disconnect()
end)

check("immediate startup callback waits for connection handle", function()
    local fake = {}
    local sent, closed = 0, 0
    function fake.Connect(_, _, opts)
        local h = {}
        function h:Send(bytes)
            assert(bytes == ping_wire)
            sent = sent + 1
            return true
        end
        function h:Disconnect()
            closed = closed + 1
            opts.onDisconnect("local disconnect")
        end
        opts.onConnect()
        return h
    end
    local t = load("Skynet/transport.lua")(fake, json, U32BE).new({
        onConnect = function(c) assert(c:Send({action="system.ping"})) end,
    })
    assert(t:Connect("127.0.0.1", 6736))
    assert(t.state == "connected" and sent == 1)
    t:Disconnect()
    assert(closed == 1 and t.state == "disconnected")
end)

check("synchronous connect error reported once", function()
    local fake = {}
    function fake.Connect(_, _, opts)
        opts.onError("failed")
        return nil, "failed"
    end
    local calls = 0
    local t = load("Skynet/transport.lua")(fake, json, U32BE).new({
        onClose = function(_, reason, failed)
            assert(reason == "failed" and failed)
            calls = calls + 1
        end,
    })
    assert(not t:Connect("127.0.0.1", 6736))
    assert(t.state == "disconnected" and calls == 1)
end)

check("EOF mid-header or payload reports truncation", function()
    for _, split in ipairs({2, 10}) do
        local t, s, e = open()
        s:ready()
        s:read(wire('{"action":"x"}'):sub(1,split))
        s:read(nil, 0)
        assert(t.state == "disconnected" and #e.close == 1 and e.close[1][2])
        assert(e.close[1][1] == "connection ended within a frame")
    end
end)

check("formatted JSON with embedded newlines", function()
    local t, s, e = open()
    s:ready()
    s:read(wire('{\n "action": "system.pong"\n}'))
    assert(#e.messages == 1 and e.messages[1].action == "system.pong")
    t:Disconnect()
end)

print(string.format("SkyNet transport: %d passed, 0 failed", passed))
