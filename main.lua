-- UI-free core. No connection is opened until the user asks.
local json_ok, json = pcall(function()
    local decoder = dofile("JSON/lunajson/decoder.lua")
    local encoder = dofile("JSON/lunajson/encoder.lua")
    local adapter = dofile("JSON/lunajson/adapter.lua")
    return adapter(decoder, encoder)
end)
local tcp_ok, tcp = pcall(dofile, "TCP/client.lua")
local probe_ok, probe = pcall(dofile, "tests/json_probe.lua")

-- VO resolves plugin-relative files during initialization. Retain all
-- module handles here instead of loading files in later game callbacks.
local frame_ok, framer = pcall(dofile, "Skynet/u32be.lua")
local frame_probe_ok, frame_probe = pcall(dofile, "tests/frame_probe.lua")
local transport_ok, transport = pcall(function()
    if not tcp_ok or not json_ok or not frame_ok then
        error("dependency load failed")
    end
    return dofile("Skynet/transport.lua")(tcp, json, framer)
end)

local function report(message)
    print("[Skynet] " .. tostring(message))
end

local function run_probe()
    report("Lua runtime: " .. tostring(_VERSION))
    report("TCPSocket: " .. type(TCPSocket))
    if tcp_ok and type(tcp) == "table" and type(tcp.Connect) == "function" then
        report("Bundled TCP loads: PASS")
    else
        report("Bundled TCP loads: FAIL (" .. tostring(tcp) .. ")")
    end
    if not json_ok or type(json) ~= "table" then
        report("Lunajson load: FAIL (" .. tostring(json) .. ")")
        return
    end
    if not probe_ok or type(probe) ~= "table" then
        report("JSON probe load: FAIL (" .. tostring(probe) .. ")")
        return
    end
    report("Lunajson load: PASS")
    local ok, result = pcall(probe.run, json, report)
    if not ok then report("JSON probe failed: " .. tostring(result)) end
end

RegisterUserCommand("skynetjsontest", run_probe)
RegisterUserCommand("skynetframetest", function()
    if not frame_ok then
        report("U32BE load: FAIL (" .. tostring(framer) .. ")")
        return
    end
    if not frame_probe_ok then
        report("Framing probe load: FAIL (" .. tostring(frame_probe) .. ")")
        return
    end
    local ok, err = pcall(frame_probe.run, framer, report)
    if not ok then report("Framing probe failed: " .. tostring(err)) end
end)


-- First live transport test. Use only the documented local development
-- endpoint and the public system.ping RPC; no credentials are sent.
local ping
local function run_ping()
    if ping and ping.state ~= "disconnected" then
        report("Ping already active. Use /skynetdisconnect to cancel.")
        return
    end
    if not tcp_ok or not json_ok then
        report("Dependency load failed; run /skynetjsontest")
        return
    end
    if not frame_ok then
        report("U32BE load failed; run /skynetframetest")
        return
    end
    if not transport_ok then
        report("Transport load failed: " .. tostring(transport))
        return
    end
    local pong = false
    ping = transport.new({
        onConnect = function(client)
            report("TCP connected")
            local sent, err = client:Send({action = "system.ping"})
            if not sent then
                report("Ping send failed: " .. tostring(err))
                client:Disconnect()
            else
                report("system.ping sent")
            end
        end,
        onMessage = function(client, message)
            if message.action == "system.pong" then
                pong = true
                report("system.pong received: PASS")
                client:Disconnect()
            end
        end,
        onClose = function(_, reason, failed)
            if failed then
                report("Transport error: " .. tostring(reason))
            elseif not pong then
                report("Ping ended without pong: " .. tostring(reason))
            end
            report("TCP disconnected")
        end,
    })
    report("Connecting to 127.0.0.1:6736")
    ping:Connect("127.0.0.1", 6736)
end

RegisterUserCommand("skynetping", run_ping)
RegisterUserCommand("skynetdisconnect", function()
    if ping and ping.state ~= "disconnected" then
        ping:Disconnect()
    else
        report("No active SkyNet connection")
    end
end)
