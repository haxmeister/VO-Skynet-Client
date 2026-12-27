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

local output = dofile("Skynet/output.lua")(print)
local report, report_error = output.info, output.error
local function report_probe(message)
    if string.match(message, "^FAIL ") or string.match(message, "^WARN ")
        or string.match(message, "[1-9]%d* failed")
        or string.match(message, "[1-9]%d* warnings") then
        report_error(message)
    else
        report(message)
    end
end

local function run_probe()
    report("Lua runtime: " .. tostring(_VERSION))
    report("TCPSocket: " .. type(TCPSocket))
    if tcp_ok and type(tcp) == "table" and type(tcp.Connect) == "function" then
        report("Bundled TCP loads: PASS")
    else
        report_error("Bundled TCP loads: FAIL (" .. tostring(tcp) .. ")")
    end
    if not json_ok or type(json) ~= "table" then
        report_error("Lunajson load: FAIL (" .. tostring(json) .. ")")
        return
    end
    if not probe_ok or type(probe) ~= "table" then
        report_error("JSON probe load: FAIL (" .. tostring(probe) .. ")")
        return
    end
    report("Lunajson load: PASS")
    local ok, result = pcall(probe.run, json, report_probe)
    if not ok then report_error("JSON probe failed: " .. tostring(result)) end
end

local function run_frame_probe()
    if not frame_ok then
        report_error("U32BE load: FAIL (" .. tostring(framer) .. ")")
        return
    end
    if not frame_probe_ok then
        report_error("Framing probe load: FAIL (" .. tostring(frame_probe) .. ")")
        return
    end
    local ok, err = pcall(frame_probe.run, framer, report_probe)
    if not ok then report_error("Framing probe failed: " .. tostring(err)) end
end


-- Store the core's preferences separately from optional UI plugins.
-- Keep native calls inside functions so an unavailable gkini API cannot
-- break module loading under VO's strict global sandbox.
local settings, settings_warning = dofile("Skynet/settings.lua")(
    function(section, key, default) return gkini.ReadString(section, key, default) end,
    function(section, key, value) return gkini.WriteString(section, key, value) end)
if settings_warning then report_error(settings_warning) end

-- A persistent development session. No credentials or automatic
-- reconnects yet. All modules are loaded during initialization.
local session
local function emit(name, data)
    if name == "SKYNET_CLIENT_STATE" then
        if data.state == "connecting" then
            report("Connecting to " .. data.host .. ":" .. data.port)
        elseif data.state == "connected" then
            report("Connected")
        elseif data.failed then
            report_error("Disconnected: " .. tostring(data.reason))
        else
            report("Disconnected: " .. tostring(data.reason))
        end
    elseif name == "SKYNET_CLIENT_REQUEST_RESULT" and data.action == "system.ping" then
        if data.received then
            report("system.pong received: PASS")
        else
            report_error("Ping failed: " .. tostring(data.reason))
        end
    end
    local ok = pcall(function() ProcessEvent(name, data) end)
    if not ok then report_error("Could not dispatch " .. name) end
end

if transport_ok then
    local ok, result = pcall(function()
        return dofile("Skynet/session.lua")(transport, function() return Timer() end, emit, settings)
    end)
    if ok then session = result else report_error("Session load failed: " .. tostring(result)) end
else
    report_error("Transport load failed: " .. tostring(transport))
end

local function ready()
    if not session then
        report_error("Core not available. Run /skynet test json and /skynet test framing.")
        return false
    end
    return true
end

local function connect()
    if not ready() then return end
    local ok, err = session.Connect()
    if not ok then report_error(err) end
end
local function disconnect()
    if not ready() then return end
    local ok, err = session.Disconnect()
    if not ok then report_error(err) end
end
local function status_command()
    if not ready() then return end
    local status = session.Status()
    report(status.state .. " (" .. status.host .. ":" .. status.port
        .. "), pending requests: " .. status.pending)
end
local function ping()
    if not ready() then return end
    local id, err = session.Request({action = "system.ping"}, "system.pong")
    if not id then report_error("Ping failed: " .. tostring(err)) end
end

local function show_server()
    local server = settings.GetServer()
    report("Server: " .. server.host .. ":" .. server.port)
end

local function server_command(args)
    if not args[2] then
        show_server()
        return
    end
    local action = string.lower(args[2])
    local ok, err
    if action == "set" and args[3] and args[4] and not args[5] then
        if not ready() then return end
        ok, err = session.SetServer(args[3], args[4])
    elseif action == "reset" and not args[3] then
        if not ready() then return end
        ok, err = session.ResetServer()
    else
        report_error("Usage: /skynet server [set <host> <port> | reset]")
        return
    end
    if not ok then report_error(err); return end
    local server = settings.GetServer()
    report("Saved server: " .. server.host .. ":" .. server.port)
end

local function help()
    report("/skynet server - Show server settings")
    report("/skynet server set <host> <port> - Save a new server")
    report("/skynet server reset - Restore the default server")
    report("/skynet connect - Connect to the server")
    report("/skynet disconnect - Close the connection")
    report("/skynet status - Show connection status")
    report("/skynet ping - Test the connection")
    report("/skynet test json - Test the JSON codec")
    report("/skynet test framing - Test message framing")
    report("/skynet help - Show this list")
end

local commands = {
    connect = connect, disconnect = disconnect, status = status_command,
    ping = ping, help = help,
}
local tests = {json = run_probe, framing = run_frame_probe}

-- VO calls command handlers with the command name and a table of words.
-- Keep the command name separate from its subcommands and arguments.
RegisterUserCommand("skynet", function(_, args)
    if args == nil or args[1] == nil then
        help()
        return
    end
    local name = string.lower(args[1])
    if name == "server" then
        server_command(args)
        return
    end
    if name == "test" then
        local test = args[2] and tests[string.lower(args[2])]
        if not test or args[3] ~= nil then
            report_error("Usage: /skynet test json or /skynet test framing")
            return
        end
        test()
        return
    end
    local command = commands[name]
    if not command then
        report_error("Unknown command. Use /skynet help.")
    elseif args[2] ~= nil then
        report_error("Usage: /skynet " .. name)
    else
        command()
    end
end)

if session then
    local lifecycle = {}
    function lifecycle:UNLOAD_INTERFACE()
        session.Stop()
    end
    function lifecycle:PLAYER_LOGGED_OUT()
        session.Disconnect()
    end
    RegisterEvent(lifecycle, "UNLOAD_INTERFACE")
    RegisterEvent(lifecycle, "PLAYER_LOGGED_OUT")

    local api = {
        version = 1,
        Connect = session.Connect, Disconnect = session.Disconnect,
        Status = session.Status, Request = session.Request,
        GetServer = session.GetServer, SetServer = session.SetServer,
        ResetServer = session.ResetServer,
        Print = report, PrintError = report_error,
    }
    -- declare is used by VO plugins to publish shared globals. Older
    -- versions of the game also allow a normal global assignment.
    local ok = pcall(function() declare("SkynetClient", api) end)
    if not ok then ok = pcall(function() SkynetClient = api end) end
    if ok then
        emit("SKYNET_CLIENT_READY", {version = api.version})
    else
        report_error("Could not publish SkynetClient API")
    end
end
