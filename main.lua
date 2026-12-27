-- Dependency evaluation only. No UI is created or socket opened.
local json_ok, json = pcall(function()
    local decoder = dofile("JSON/lunajson/decoder.lua")
    local encoder = dofile("JSON/lunajson/encoder.lua")
    local adapter = dofile("JSON/lunajson/adapter.lua")
    return adapter(decoder, encoder)
end)
local tcp_ok, tcp = pcall(dofile, "TCP/client.lua")
local probe_ok, probe = pcall(dofile, "tests/json_probe.lua")

local function report(message)
    print("[Skynet] " .. tostring(message))
end

local function run_probe()
    report("Lua runtime: " .. tostring(_VERSION))
    report("TCPSocket: " .. type(TCPSocket))
    report("setmetatable: " .. type(setmetatable))
    report("getmetatable: " .. type(getmetatable))
    report("require: " .. type(require))
    report("loadstring: " .. type(loadstring))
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
