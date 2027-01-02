-- Test the actual command and public API paths in a restricted VO stand-in.
local restricted = assert(dofile("tests/restricted_loader.lua"))
local registered, listeners, events, timers = {}, {}, {}, {}
local socket_api, sockets = dofile("tests/mock_tcp_socket.lua")()
local messages = {}
local saved, write_mode, writes = {}, nil, 0
local game_connected, character, character_name = false, 0, nil
local target_name, target_id, radar_players, radar_names = nil, nil, {}, {}
local game_time = 1000
local env
local load, globals = restricted({
    print = function(message)
        messages[#messages + 1] = tostring(message)
    end,
    gkini = {
        ReadString = function(section, key, default)
            assert(section == "skynet" and (key == "server_v1" or key == "auto_connect_v1" or key == "account_v1"))
            if write_mode == "read_error" then error("read failed") end
            return saved[key] or default
        end,
        WriteString = function(section, key, value)
            assert(section == "skynet" and (key == "server_v1" or key == "auto_connect_v1" or key == "account_v1"))
            writes = writes + 1
            if write_mode == "fail" then return false end
            if write_mode == "throw" then error("write failed") end
            if write_mode ~= "ignore" then saved[key] = value end
            -- VO normally returns nil on success.
        end,
    },
    gkmisc = {GetGameTime = function() return game_time end},
    IsConnected = function() return game_connected end,
    GetCharacterID = function() return character end,
    GetPlayerName = function(id)
        if id == nil or id == character then return character_name end
        return radar_names[id]
    end,
    GetTargetInfo = function() return target_name end,
    GetCharacterIDByName = function(name)
        if name == target_name then return target_id end
    end,
    ForEachPlayer = function(callback)
        for _, id in ipairs(radar_players) do callback(id) end
    end,
    RegisterUserCommand = function(name, callback)
        assert(type(callback) == "function" and not registered[name])
        registered[name] = callback
    end,
    RegisterEvent = function(handler, name)
        listeners[name] = listeners[name] or {}
        listeners[name][#listeners[name]+1] = handler
    end,
    ProcessEvent = function(name, data)
        events[#events+1] = {name = name, data = data}
        for _, handler in ipairs(listeners[name] or {}) do
            handler[name](handler, name, data)
        end
    end,
    declare = function(name, value) rawset(env, name, value) end,
    Timer = function()
        local timer = {}
        function timer:SetTimeout(ms, fn)
            self.ms, self.fn, self.killed = ms, fn, false
        end
        function timer:Kill() self.killed = true end
        -- Deliberately permit firing killed timers to test stale callbacks.
        function timer:fire() self.fn() end
        timers[#timers+1] = timer
        return timer
    end,
    TCPSocket = socket_api,
    assert = assert,
    log_print = function(msg) messages[#messages+1] = msg end,
})
env = globals
assert(rawget(env, "setmetatable") == nil and rawget(env, "getmetatable") == nil)
load("main.lua")
local api = assert(rawget(env, "SkynetClient"))
assert(api.version == 1)
assert(events[1].name == "SKYNET_CLIENT_READY")
assert(listeners.CHARINFOMENU_TOGGLE and #listeners.CHARINFOMENU_TOGGLE == 1)
-- Plugin-relative dofile is not usable in later callbacks in VO.
env.dofile = function(path)
    error("plugin-relative dofile outside initialization: " .. path)
end
assert(registered.skynet and registered.say_public and registered.say_alliance)
assert(registered["\127c8a2ffPublic:"] and registered["\12700ffffAlliance:"])
for name in pairs(registered) do
    assert(name == "skynet" or name == "say_public" or name == "say_alliance"
        or name == "\127c8a2ffPublic:" or name == "\12700ffffAlliance:", "unexpected command: " .. name)
end
local function command(...)
    registered.skynet("skynet", {...})
end
assert(#sockets == 0 and #timers == 0 and writes == 0, "unexpected side effects at load time")
command("test", "json")
command("test", "framing")
assert(#sockets == 0 and #timers == 0, "probe opened a socket or timer")
local output = table.concat(messages, "\n")
assert(output:find("Bundled TCP loads: PASS", 1, true), output)
assert(output:find("Lunajson load: PASS", 1, true), output)
assert(not output:find("undeclared variable", 1, true), output)
assert(output:match("JSON compatibility: %d+ passed, 0 failed"), output)
assert(output:match("JSON policy observations: 0 warnings / %d+ checks"), output)
assert(output:match("U32BE framing: %d+ passed, 0 failed"), output)
local orange, white, red = "\127FF7E00[Skynet]", "\127FFFFFF", "\127FF0001"
assert(messages[1]:sub(1, #orange + #white) == orange .. white)
command("chat", "native", "on")
assert(messages[#messages] == orange .. red .. " Native chat controls unavailable" .. white)
assert(#timers == 0)
assert(not api.SendChat("public", "not connected"))
command("ping")
assert(messages[#messages] == orange .. red .. " Ping failed: not connected" .. white)
command("status")
assert(messages[#messages] == orange .. white
    .. " disconnected (127.0.0.1:6736), pending requests: 0" .. white)
api.Print("Test message")
assert(messages[#messages] == orange .. white .. " Test message" .. white)
api.PrintError("Test error")
assert(messages[#messages] == orange .. red .. " Test error" .. white)
-- No arguments and explicit help both show the command list.
registered.skynet("skynet", nil)
assert(messages[#messages] == orange .. white .. " /skynet help - Show this list" .. white)
command()
assert(messages[#messages] == orange .. white .. " /skynet help - Show this list" .. white)
command("help")
assert(messages[#messages] == orange .. white .. " /skynet help - Show this list" .. white)
command("unknown")
assert(messages[#messages] == orange .. red .. " Unknown command. Use /skynet help." .. white)
command("connect", "extra")
assert(messages[#messages] == orange .. red .. " Usage: /skynet connect" .. white)
command("test")
assert(messages[#messages] == orange .. red .. " Usage: /skynet test [json | framing | target | faction | intelligence | navmap]" .. white)
command("test", "unknown")
assert(messages[#messages] == orange .. red .. " Usage: /skynet test [json | framing | target | faction | intelligence | navmap]" .. white)
command("test", "json", "extra")
assert(messages[#messages] == orange .. red .. " Usage: /skynet test [json | framing | target | faction | intelligence | navmap]" .. white)

-- The target probe must be usable without a Skynet connection, and must
-- never claim agreement for incomplete or conflicting VO lookups.
command("test", "target")
assert(messages[#messages]:find("Enter the game before testing a target", 1, true))
game_connected, character, character_name = true, 123, "Local Pilot"
command("test", "target")
assert(messages[#messages]:find("Select another player", 1, true))
target_name = "*NPC"
command("test", "target")
assert(messages[#messages]:find("NPC targets", 1, true))
target_name = "Asteroid"
command("test", "target")
assert(messages[#messages]:find("NOT CONFIRMED", 1, true))
target_name, target_id = "Other Pilot", 98765
radar_players, radar_names = {98765, 123}, {[98765] = "Other Pilot"}
command("test", "target")
assert(messages[#messages - 4] == orange .. white .. " Target: Other Pilot" .. white)
assert(messages[#messages - 3] == orange .. white .. " GetCharacterIDByName: 98765" .. white)
assert(messages[#messages - 2] == orange .. white .. " GetPlayerName: Other Pilot" .. white)
assert(messages[#messages - 1] == orange .. white .. " ForEachPlayer: 98765" .. white)
assert(messages[#messages] == orange .. white .. " Target ID agreement: PASS" .. white)
target_id = 56789
command("test", "target")
assert(messages[#messages]:find("NOT CONFIRMED", 1, true))
target_id = 98765
radar_players, radar_names[56789] = {98765, 56789}, "Other Pilot"
command("test", "target")
assert(messages[#messages - 1]:find("ambiguous target name", 1, true))
assert(messages[#messages]:find("NOT CONFIRMED", 1, true))
radar_players = {98765}
local original_lookup = env.GetCharacterIDByName
env.GetCharacterIDByName = nil
command("test", "target")
assert(messages[#messages]:find("NOT CONFIRMED", 1, true))
env.GetCharacterIDByName = original_lookup
local original_radar = env.ForEachPlayer
env.ForEachPlayer = nil
command("test", "target")
assert(messages[#messages - 1]:find("ForEachPlayer: unavailable", 1, true))
assert(messages[#messages]:find("NOT CONFIRMED", 1, true))
env.ForEachPlayer = function(callback)
    original_radar(callback)
    target_name = "Different Pilot"
end
command("test", "target")
assert(messages[#messages]:find("Target changed or became unavailable", 1, true))
env.ForEachPlayer = original_radar
target_name, target_id, radar_players, radar_names = nil, nil, {}, {}
game_connected, character, character_name = false, 0, nil
assert(#sockets == 0 and #timers == 0 and writes == 0 and #events == 1)
print("Local target ID probe, missing and conflicting lookups, and no side effects: PASS")
command("STATUS")
assert(messages[#messages] == orange .. white
    .. " disconnected (127.0.0.1:6736), pending requests: 0" .. white)
assert(#sockets == 0 and #timers == 0)
command("server")
assert(messages[#messages] == orange .. white .. " Server: 127.0.0.1:6736" .. white)
assert(writes == 0)
command("server", "set", "example.net", "6789")
assert(messages[#messages] == orange .. white .. " Saved server: example.net:6789" .. white)
assert(saved.server_v1 == "example.net:6789" and writes == 1)
assert(api.GetServer().host == "example.net" and api.Status().port == 6789)
assert(events[#events].name == "SKYNET_CLIENT_SETTINGS" and events[#events].data.port == 6789)
local copy = api.GetServer()
copy.host = "bad"
assert(api.GetServer().host == "example.net")
-- Invalid input, missing arguments, failed or ignored writes leave the
-- previous saved destination and live settings alone.
for _, input in ipairs({
    {"https://example.net", "80"}, {"bad host", "80"}, {"a..b", "80"},
    {"256.1.1.1", "80"}, {"127.0.0.01", "80"}, {"-host", "80"},
    {"example.net", "0"}, {"example.net", "65536"}, {"example.net", "1e3"},
    {"example.net", "12.5"}, {"example.net", "-1"}, {"example.net", ""},
}) do
    assert(not api.SetServer(input[1], input[2]))
end
command("server", "set", "example.net")
assert(writes == 1)
for _, mode in ipairs({"fail", "throw", "ignore"}) do
    write_mode = mode
    assert(not api.SetServer("other.example.net", 8080))
    assert(api.GetServer().host == "example.net")
    assert(saved.server_v1 == "example.net:6789")
end
write_mode = nil
command("server", "reset")
assert(api.GetServer().host == "127.0.0.1" and api.GetServer().port == 6736)
assert(saved.server_v1 == "127.0.0.1:6736")
assert(#sockets == 0 and #timers == 0)
print("Mock VO module load, command dispatch, probes, settings and exact chat colors: PASS")

local function wire(payload)
    local n = #payload
    return string.char(math.floor(n / 16777216) % 256,
        math.floor(n / 65536) % 256, math.floor(n / 256) % 256, n % 256) .. payload
end
local ping = wire('{"action":"system.ping"}')
local pong = wire('{"action":"system.pong"}')
local function count(name)
    local n = 0
    for _, event in ipairs(events) do if event.name == "SKYNET_CLIENT_" .. name then n=n+1 end end
    return n
end
local function last(name)
    for i=#events,1,-1 do
        if events[i].name == "SKYNET_CLIENT_" .. name then return events[i].data end
    end
end

command("connect")
assert(#sockets == 1 and sockets[1].host == "127.0.0.1" and sockets[1].port == 6736)
assert(api.Status().state == "connecting" and last("STATE").state == "connecting")
local before_writes = writes
assert(not api.SetServer("example.net", 9000))
assert(writes == before_writes and api.Status().host == "127.0.0.1")
assert(timers[1].ms == 10000 and not timers[1].killed)
command("connect")
assert(#sockets == 1)
local first = sockets[1]
first:ready()
assert(api.Status().state == "connected" and timers[1].killed)
assert(messages[#messages] == orange .. white .. " Connected" .. white)
command("server", "reset")
assert(messages[#messages] == orange .. red .. " Disconnect before changing server settings" .. white)
assert(writes == before_writes)
timers[1]:fire()
assert(api.Status().state == "connected")
command("ping")
assert(table.concat(first.sent) == ping)
assert(api.Status().pending == 1 and timers[2].ms == 10000)
command("ping")
assert(#timers == 2 and table.concat(first.sent) == ping)
assert(messages[#messages] == orange .. red .. " Ping failed: request already pending" .. white)
first:read(pong:sub(1,2))
first:read(pong:sub(3,10))
assert(first.disconnects == 0 and count("REQUEST_RESULT") == 0)
first:read(pong:sub(11))
assert(first.disconnects == 0 and api.Status().pending == 0 and timers[2].killed)
assert(last("REQUEST_RESULT").received and last("REQUEST_RESULT").message.action == "system.pong")
assert(last("MESSAGE").action == "system.pong")
assert(messages[#messages] == orange .. white .. " system.pong received: PASS" .. white)
command("ping")
assert(table.concat(first.sent) == ping .. ping)
timers[2]:fire() -- old timer, same reply action
assert(api.Status().pending == 1 and api.Status().state == "connected")
first:read(pong .. wire('{"action":"sighting.reported"}'))
assert(count("REQUEST_RESULT") == 2 and last("MESSAGE").action == "sighting.reported")
assert(first.disconnects == 0 and api.Status().pending == 0)
print("Persistent connection, ping, duplicate request, unsolicited events: PASS")

-- Request results may arrive out of order. A server error is still a reply.
local a = assert(api.Request({action="system.ping"}, "system.pong"))
local b = assert(api.Request({action="system.database_ping"}, "system.database_pong"))
assert(b > a and api.Status().pending == 2)
first:read(wire('{"action":"system.database_pong","ok":0,"error":"test"}'))
assert(last("REQUEST_RESULT").request_id == b and last("REQUEST_RESULT").received
    and last("REQUEST_RESULT").message.ok == 0)
first:read(pong)
assert(last("REQUEST_RESULT").request_id == a and api.Status().pending == 0)
assert(not api.Request({}, "system.pong"))
assert(not api.Request({action = "test"}, ""))
assert(not api.Request({action = "test", [1]=1}, "test_result"))
assert(api.Status().pending == 0)
-- Invalid messages must not reach the socket. Snapshots are independent.
local status = api.Status()
status.state = "bad"
assert(api.Status().state == "connected")
print("Public request API, matching replies and status: PASS")

local n = count("REQUEST_RESULT")
local c = assert(api.Request({action="system.ping"}, "system.pong"))
local d = assert(api.Request({action="system.database_ping"}, "system.database_pong"))
local expired = timers[#timers-1]
expired:fire()
assert(first.disconnects == 1 and api.Status().state == "disconnected")
assert(last("STATE").failed and last("STATE").reason == "request timed out: system.ping")
assert(count("REQUEST_RESULT") == n+2)
local failures = {}
for _, e in ipairs(events) do
    if e.name == "SKYNET_CLIENT_REQUEST_RESULT" and not e.data.received then
        failures[e.data.request_id] = true
    end
end
assert(failures[c] and failures[d])
command("connect")
local second = sockets[2]
expired:fire()
assert(api.Status().state == "connecting")
timers[#timers]:fire()
assert(second.disconnects == 1 and api.Status().state == "disconnected")
assert(last("STATE").reason == "connection timed out")
assert(messages[#messages] == orange .. red .. " Disconnected: connection timed out" .. white)
print("Connection and request timeouts, stale callbacks and cleanup: PASS")

assert(api.Connect())
local third = sockets[3]
third:ready()
assert(api.Request({action="system.ping"}, "system.pong"))
command("disconnect")
assert(third.disconnects == 1 and api.Status().state == "disconnected")
assert(not last("REQUEST_RESULT").received)
assert(api.Connect())
local fault = sockets[4]
fault:ready()
assert(api.Request({action="system.ping"}, "system.pong"))
fault:read(nil, "mock read failure")
assert(fault.disconnects == 1 and api.Status().state == "disconnected")
assert(last("STATE").failed and not last("REQUEST_RESULT").received)
-- One broken event listener must not take down the connection.
env.RegisterEvent({SKYNET_CLIENT_MESSAGE = function() error("listener failure") end},
    "SKYNET_CLIENT_MESSAGE")
assert(api.Connect())
local fourth = sockets[5]
fourth:ready()
fourth:read(wire('{"action":"sighting.reported"}'))
assert(api.Status().state == "connected")
env.ProcessEvent("PLAYER_LOGGED_OUT", {})
assert(fourth.disconnects == 1 and api.Status().state == "disconnected")
assert(api.Connect())
local fifth = sockets[6]
env.ProcessEvent("UNLOAD_INTERFACE", {})
assert(fifth.disconnects == 1 and api.Status().state == "disconnected")
assert(not api.Connect())
print("Manual disconnect, logout and unload: PASS")

-- Independent output test: hostile control bytes cannot change colors.
local lines = {}
local formatter = dofile("Skynet/output.lua")(function(s) lines[#lines+1]=s end)
formatter.info("one\n\127FF0001two\0")
formatter.error("error\r\t")
assert(lines[1] == orange .. white .. " one  FF0001two " .. white)
assert(lines[2] == orange .. red .. " error  " .. white)
formatter.chat("alliance", "Pilot\nName", {faction_color = "ff00AA", guild_tag = "ITO"}, "A\127FF0000B")
assert(lines[3] == "\12700ffff[Alliance] \127FF00AA[ITO] Pilot Name\12700ffff: A FF0000B" .. white)
formatter.chat("public", "Unknown", {guild_tag = "[bad]", faction_color = "bad"}, "Hello")
assert(lines[4] == "\127c8a2ff[Public] " .. white .. "Unknown\127c8a2ff: Hello" .. white)
assert(formatter.chat_prompt("public") == "\127c8a2ffPublic:")
assert(formatter.chat_prompt("alliance") == "\12700ffffAlliance:")
formatter.chat("invalid", "Pilot", {}, "Message")
assert(#lines == 4 and formatter.chat_prompt("invalid") == nil)
print("Chat formatter colors, status prefix and control-byte escaping: PASS")

-- Start a fresh core in the same game configuration store, as if the
-- interface were reloaded. It must read the saved endpoint at startup.
local function reload(expect_connection, expect_native_poll)
    registered, listeners, events, timers = {}, {}, {}, {}
    env.dofile = load
    local count, old_writes = #sockets, writes
    load("main.lua")
    env.dofile = function() error("late dofile") end
    api = assert(rawget(env, "SkynetClient"))
    assert(#sockets == count + (expect_connection and 1 or 0))
    assert(#timers == (expect_connection and 1 or 0) + (expect_native_poll and 1 or 0) and writes == old_writes)
end
reload()
assert(api.SetServer("test.example.net", 9876))
env.ProcessEvent("UNLOAD_INTERFACE", {})
reload()
assert(api.Status().host == "test.example.net" and api.Status().port == 9876)
command("connect")
local configured = sockets[#sockets]
assert(configured.host == "test.example.net" and configured.port == 9876)
assert(last("STATE").host == configured.host and last("STATE").port == configured.port)
command("disconnect")
assert(configured.disconnects == 1)
assert(api.ResetServer())
env.ProcessEvent("UNLOAD_INTERFACE", {})
reload()
assert(api.Status().host == "127.0.0.1" and api.Status().port == 6736)
env.ProcessEvent("UNLOAD_INTERFACE", {})
saved.server_v1 = "bad config"
reload()
assert(api.Status().host == "127.0.0.1" and api.Status().port == 6736)
assert(saved.server_v1 == "bad config")
assert(messages[#messages] == orange .. red .. " Invalid saved server settings; using defaults" .. white)
env.ProcessEvent("UNLOAD_INTERFACE", {})
write_mode = "read_error"
reload()
assert(api.Status().host == "127.0.0.1" and api.Status().port == 6736)
assert(messages[#messages-2] == orange .. red .. " Could not read saved server settings; using defaults" .. white)
assert(messages[#messages-1] == orange .. red .. " Invalid or unreadable automatic connection setting; using off" .. white)
assert(messages[#messages] == orange .. red .. " Could not read saved game credentials; automatic login off" .. white)
env.ProcessEvent("UNLOAD_INTERFACE", {})
print("Saved endpoint reload, configured socket destination, reset and recovery: PASS")

-- Automatic connection is an independent opt-in, persisted across reloads.
write_mode, saved.server_v1 = nil, "127.0.0.1:6736"
reload()
local count_before = #sockets
assert(api.GetAutoConnect() == false)
command("server", "auto")
assert(messages[#messages] == orange .. white .. " Automatic connection: off" .. white)
game_connected, character = true, 123
env.ProcessEvent("PLAYER_ENTERED_GAME", {})
assert(#sockets == count_before)
command("server", "auto", "maybe")
assert(messages[#messages] == orange .. red .. " Usage: /skynet server auto [on | off]" .. white)
assert(not api.SetAutoConnect("1"))
write_mode = "fail"
assert(not api.SetAutoConnect(true) and not api.GetAutoConnect())
write_mode = "ignore"
assert(not api.SetAutoConnect(true) and not api.GetAutoConnect())
write_mode = nil
command("server", "auto", "on")
assert(api.GetAutoConnect() and saved.auto_connect_v1 == "1")
assert(api.Status().auto_connect and last("SETTINGS").auto_connect)
assert(#sockets == count_before+1 and api.Status().state == "connecting")
local automatic = sockets[#sockets]
assert(automatic.host == "127.0.0.1" and automatic.port == 6736)
env.ProcessEvent("PLAYER_ENTERED_GAME", {}) -- duplicate
assert(#sockets == count_before+1)
automatic:ready()
command("disconnect")
assert(automatic.disconnects == 1)
env.ProcessEvent("PLAYER_ENTERED_GAME", {})
command("server", "auto", "on")
assert(#sockets == count_before+1, "manual disconnect must not retry")
game_connected, character = false, 0
env.ProcessEvent("PLAYER_LOGGED_OUT", {})
env.ProcessEvent("UNLOAD_INTERFACE", {})
reload()
assert(api.GetAutoConnect() and api.Status().state == "disconnected")
game_connected, character = true, 321
env.ProcessEvent("PLAYER_ENTERED_GAME", {})
assert(#sockets == count_before+2)
timers[#timers]:fire()
assert(api.Status().state == "disconnected")
env.ProcessEvent("PLAYER_ENTERED_GAME", {})
assert(#sockets == count_before+2, "failed connection must not retry")
env.ProcessEvent("UNLOAD_INTERFACE", {})
-- A reload while already in the game uses the guarded native state query.
reload(true)
local after_reload = sockets[#sockets]
assert(api.Status().state == "connecting")
assert(last("STATE").state == "connecting" and events[1].name == "SKYNET_CLIENT_READY")
after_reload:ready()
command("server", "auto", "off")
assert(not api.GetAutoConnect() and saved.auto_connect_v1 == "0")
assert(api.Status().state == "connected", "turning off does not disconnect")
env.ProcessEvent("SERVER_DISCONNECTED", {})
assert(after_reload.disconnects == 1 and api.Status().state == "disconnected")
game_connected, character = false, 0
env.ProcessEvent("UNLOAD_INTERFACE", {})
reload()
assert(not api.GetAutoConnect())
assert(api.SetAutoConnect(true))
assert(api.Status().state == "disconnected", "no automatic connection at login screen")
assert(api.SetServer("other.example.net", 9876))
assert(api.GetAutoConnect(), "server changes must not change automatic preference")
env.ProcessEvent("UNLOAD_INTERFACE", {})
reload()
game_connected, character = true, 123
env.ProcessEvent("PLAYER_ENTERED_GAME", {})
local new_endpoint = sockets[#sockets]
assert(new_endpoint.host == "other.example.net" and new_endpoint.port == 9876)
env.ProcessEvent("UNLOAD_INTERFACE", {})
assert(new_endpoint.disconnects == 1)
assert(not api.SetAutoConnect(false), "unloaded core cannot change preferences")
-- An enabled setting must not override a corrupt server address.
saved.server_v1 = "bad endpoint"
reload()
env.ProcessEvent("PLAYER_ENTERED_GAME", {})
assert(api.GetAutoConnect() and api.Status().state == "disconnected")
env.ProcessEvent("UNLOAD_INTERFACE", {})
saved.server_v1, saved.auto_connect_v1 = "127.0.0.1:6736", "yes"
reload()
assert(not api.GetAutoConnect() and api.Status().state == "disconnected")
env.ProcessEvent("UNLOAD_INTERFACE", {})
print("Automatic connection opt-in, reload, login, logout, failure and manual disconnect: PASS")

-- Account commands use the current VO character. Only the typed API changes
-- identity, and account state is tied to a single connection.
env.ProcessEvent("UNLOAD_INTERFACE", {})
saved.server_v1, saved.auto_connect_v1 = "127.0.0.1:6736", "0"
game_connected, character, character_name = false, 0, nil
reload()
assert(api.GetAccount().state == "logged_out")
assert(not api.Login("LocalPilot", "test password"))
assert(api.Connect())
local account_socket = sockets[#sockets]
account_socket:ready()
assert(not api.Login("LocalPilot", "test password"))
game_connected, character = true, 123
env.ProcessEvent("PLAYER_ENTERED_GAME", {})
assert(not api.Login("LocalPilot", "test password"))
character_name = "Current Pilot"
command("account", "character")
assert(messages[#messages] == orange .. white .. " Current VO character: Current Pilot (VO ID 123)" .. white)
assert(not api.Login("bad username", "test password"))
assert(not api.Login("LocalPilot", ""))
assert(not api.Request({action="account.login", username="LocalPilot", password="test"}, "account.login_result"))
assert(not api.Request({action="account.logout"}, "account.logout_result"))
assert(not api.Request({action="account.register"}, "account.register_result"))
assert(not api.Request({action="account.character_select"}, "account.character_select_result"))
assert(not api.Request({action="system.ping"}, "account.login_result"))
assert(#account_socket.sent == 0 and api.GetAccount().state == "logged_out")
local json = dofile("JSON/lunajson/adapter.lua")(
    dofile("JSON/lunajson/decoder.lua"), dofile("JSON/lunajson/encoder.lua"))
local function decode_last(socket, offset)
    local bytes = table.concat(socket.sent):sub(offset + 1)
    local message, _, err = json.decode(bytes:sub(5))
    assert(not err and #bytes >= 5, err)
    return message
end
local login_failure = wire('{"action":"account.login_result","ok":0,"error":"Invalid username or password"}')
local login_success = wire('{"action":"account.login_result","ok":1,"player":{"id":7,"username":"LocalPilot"},"character":{"id":9,"player_id":7,"name":"Current Pilot","vo_character_id":123}}')
local logout_success = wire('{"action":"account.logout_result","ok":1}')
local old_writes = writes
local password = "disposable game password"
command("account", "login", "LocalPilot", "disposable", "game", "password")
local request = decode_last(account_socket, 0)
assert(request.action == "account.login" and request.username == "LocalPilot"
    and request.password == password and request.character_name == character_name and request.vo_character_id == 123)
assert(api.GetAccount().state == "logging_in" and api.Status().account_state == "logging_in")
assert(last("ACCOUNT").state == "logging_in")
assert(not api.Login("LocalPilot", password) and not api.Logout())
account_socket:read(login_failure)
assert(api.GetAccount().state == "logged_out" and api.Status().pending == 0)
assert(last("ACCOUNT").reason == "login rejected")
assert(messages[#messages] == orange .. red .. " Login failed. Check your game credentials." .. white)
account_socket:read(login_success) -- no matching request; no new account state
assert(api.GetAccount().state == "logged_out")
local offset = #table.concat(account_socket.sent)
local exact = "test  exact password"
local login_id = assert(api.Login("LocalPilot", exact))
assert(decode_last(account_socket, offset).password == exact)
account_socket:read(login_success)
assert(api.GetAccount().state == "logged_in" and api.Status().account_state == "logged_in")
assert(last("REQUEST_RESULT").request_id == login_id and last("REQUEST_RESULT").received)
assert(last("ACCOUNT").character.name == character_name)
assert(messages[#messages] == orange .. white .. " Logged in as Current Pilot" .. white)
local identity = api.GetAccount()
assert(identity.player.id == 7 and identity.character.id == 9 and identity.character.vo_character_id == 123)
identity.character.name = "tampered"
last("ACCOUNT").player.username = "tampered"
assert(api.GetAccount().player.username == "LocalPilot" and api.GetAccount().character.name == character_name)
command("account", "status")
assert(messages[#messages-2] == orange .. white .. " Account: LocalPilot (Current Pilot)" .. white)
assert(messages[#messages-1] == orange .. white .. " No saved game credentials" .. white)
assert(messages[#messages] == orange .. white .. " Automatic login: off" .. white)
assert(not api.Login("LocalPilot", exact))
offset = #table.concat(account_socket.sent)
command("account", "logout")
assert(decode_last(account_socket, offset).action == "account.logout")
assert(api.GetAccount().state == "logging_out")
account_socket:read(wire('{"action":"account.logout_result","ok":0}'))
assert(api.GetAccount().state == "logged_in" and last("ACCOUNT").reason == "logout rejected")
assert(api.Logout())
account_socket:read(logout_success)
assert(api.GetAccount().state == "logged_out" and not api.GetAccount().player)
assert(api.Status().state == "connected" and messages[#messages] == orange .. white .. " Logged out of Skynet" .. white)
assert(writes == old_writes and not table.concat(messages, "\n"):find(password, 1, true))
assert(not table.concat(messages, "\n"):find(exact, 1, true))
print("Account login, current VO character, logout, status, safe identity copies and no credential saves: PASS")

-- An invalid UTF-8 password is a send rejection, not a half-login.
assert(not api.Login("LocalPilot", "\255"))
assert(api.GetAccount().state == "logged_out" and api.Status().pending == 0)
assert(api.Login("LocalPilot", password))
local old_login_timer = timers[#timers]
old_login_timer:fire()
assert(api.Status().state == "disconnected" and api.GetAccount().state == "logged_out")
assert(not last("REQUEST_RESULT").received and last("ACCOUNT").reason == "disconnected")
assert(api.Connect())
account_socket = sockets[#sockets]
account_socket:ready()
assert(api.Login("LocalPilot", password))
old_login_timer:fire()
assert(api.GetAccount().state == "logging_in")
account_socket:read(wire('{"action":"account.login_result","ok":1,"player":{"id":7,"username":"LocalPilot"}}'))
assert(api.Status().state == "disconnected" and api.GetAccount().state == "logged_out")
assert(last("STATE").reason == "invalid account reply")
assert(not last("REQUEST_RESULT").received)
assert(api.Connect())
account_socket = sockets[#sockets]
account_socket:ready()
assert(api.Login("LocalPilot", password))
account_socket:read(wire('{"action":"account.login_result","ok":1,"player":{"id":7,"username":"LocalPilot"},"character":{"id":9,"player_id":7,"name":"Current Pilot","vo_character_id":456}}'))
assert(api.Status().state == "disconnected" and api.GetAccount().state == "logged_out")
assert(last("STATE").reason == "VO character ID missing or mismatched in login reply")
assert(api.Connect())
account_socket = sockets[#sockets]
account_socket:ready()
assert(api.Login("LocalPilot", password))
account_socket:read(wire('{"action":"account.login_result","ok":0,"error":"Legacy character needs administrator linking"}'))
assert(last("ACCOUNT").reason == "legacy character unlinked")
assert(api.GetAccount().state == "logged_out")
assert(api.Login("LocalPilot", password))
account_socket:read(wire('{"action":"account.login_result","ok":0,"error":"Character is retired"}'))
assert(last("ACCOUNT").reason == "character retired")
assert(api.GetAccount().state == "logged_out")
assert(messages[#messages] == orange .. red .. " This Skynet character was previously retired. Ask an administrator to remove the old record." .. white)
assert(api.Login("LocalPilot", password))
account_socket:read(login_success)
env.ProcessEvent("PLAYER_LOGGED_OUT", {})
assert(api.Status().state == "disconnected" and not api.GetAccount().character)
assert(api.SetServer("example.net", 6736))
assert(api.Connect())
account_socket = sockets[#sockets]
account_socket:ready()
assert(account_socket.host == "example.net" and account_socket.port == 6736)
local remote_writes = writes
assert(api.Login("LocalPilot", password))
local remote_request = decode_last(account_socket, 0)
assert(remote_request.action == "account.login" and remote_request.username == "LocalPilot"
    and remote_request.password == password and remote_request.character_name == character_name and remote_request.vo_character_id == 123)
assert(api.GetAccount().state == "logging_in")
account_socket:read(login_success)
assert(api.GetAccount().state == "logged_in")
assert(writes == remote_writes and not api.GetAccountSettings().saved)
assert(api.Logout())
account_socket:read(logout_success)
assert(api.GetAccount().state == "logged_out" and api.Status().state == "connected")
assert(api.Disconnect() and api.ResetServer())
assert(api.Connect())
account_socket = sockets[#sockets]
account_socket:ready()
env.RegisterEvent({SKYNET_CLIENT_ACCOUNT = function(_, _, data)
    if data.state == "logging_in" then api.Disconnect() end
end}, "SKYNET_CLIENT_ACCOUNT")
assert(api.Login("LocalPilot", password))
assert(api.Status().state == "disconnected" and #account_socket.sent == 0)
assert(api.GetAccount().state == "logged_out" and not last("REQUEST_RESULT").received)
env.ProcessEvent("UNLOAD_INTERFACE", {})
print("Account send failure, timeout, malformed reply, disconnect, remote manual login and reentrant event cleanup: PASS")

-- Saved game credentials are bound to the configured endpoint. The INI
-- encoding preserves exact bytes, but public queries/events expose no secret.
saved.server_v1, saved.auto_connect_v1, saved.account_v1 = "127.0.0.1:6736", "0", nil
game_connected, character, character_name = false, 0, nil
reload()
local prefs = api.GetAccountSettings()
assert(not prefs.saved and not prefs.auto_login and not prefs.matches_server)
assert(not api.SetAutoLogin(true))
assert(not api.SetCredentials("bad name", "test"))
assert(not api.SetCredentials("LocalPilot", ""))
command("account", "set", "LocalPilot", "test", "stored", "password")
assert(api.GetAccountSettings().username == "LocalPilot")
assert(saved.account_v1 and not saved.account_v1:find("test stored password", 1, true))
local persisted_secret = "test  | # = \"\nutf8 \195\169"
assert(api.SetCredentials("LocalPilot", persisted_secret))
local packed = saved.account_v1
prefs = api.GetAccountSettings()
assert(prefs.saved and prefs.matches_server and not prefs.auto_login)
assert(prefs.username == "LocalPilot" and not prefs.password)
assert(last("SETTINGS").account.username == "LocalPilot" and not last("SETTINGS").account.password)
prefs.username = "other"
assert(api.GetAccountSettings().username == "LocalPilot")
for _, mode in ipairs({"fail", "throw", "ignore"}) do
    write_mode = mode
    assert(not api.SetCredentials("AnotherPilot", "new test password"))
    assert(not api.ClearCredentials())
    assert(not api.SetAutoLogin(true))
    assert(saved.account_v1 == packed and api.GetAccountSettings().username == "LocalPilot")
end
write_mode = nil
assert(api.SetAutoLogin(true))
assert(api.GetAccountSettings().auto_login and saved.account_v1:sub(-2) == "|1")
assert(api.SetAutoConnect(true))
env.ProcessEvent("UNLOAD_INTERFACE", {})
reload()
assert(api.GetAccountSettings().auto_login and api.GetAutoConnect())
-- No connection until entering VO, and no login until the character name
-- is available. A later sector event can finish readiness, not retry auth.
local before = #sockets
game_connected, character = true, 123
env.ProcessEvent("PLAYER_ENTERED_GAME", {})
assert(#sockets == before + 1)
local saved_socket = sockets[#sockets]
saved_socket:ready()
assert(#saved_socket.sent == 0)
character_name = "Current Pilot"
env.ProcessEvent("PLAYER_ENTERED_SECTOR", {})
local sent = decode_last(saved_socket, 0)
assert(sent.username == "LocalPilot" and sent.password == persisted_secret
    and sent.character_name == character_name and sent.vo_character_id == 123)
assert(api.GetAccount().state == "logging_in")
env.ProcessEvent("PLAYER_ENTERED_SECTOR", {})
saved_socket:read(login_failure)
local offset_saved = #table.concat(saved_socket.sent)
env.ProcessEvent("PLAYER_ENTERED_SECTOR", {})
env.ProcessEvent("PLAYER_ENTERED_GAME", {})
assert(#table.concat(saved_socket.sent) == offset_saved and api.GetAccount().state == "logged_out")
-- Manual login without arguments reuses the saved credentials exactly.
command("account", "login")
assert(decode_last(saved_socket, offset_saved).password == persisted_secret)
saved_socket:read(login_success)
assert(api.GetAccount().state == "logged_in")
assert(api.Logout())
saved_socket:read(logout_success)
offset_saved = #table.concat(saved_socket.sent)
env.ProcessEvent("PLAYER_ENTERED_SECTOR", {})
assert(#table.concat(saved_socket.sent) == offset_saved and api.GetAccount().state == "logged_out")
assert(api.SetAutoLogin(false) and api.SetAutoLogin(true))
assert(#table.concat(saved_socket.sent) == offset_saved, "toggle must not retry a login")
assert(api.Disconnect())
assert(api.Connect())
saved_socket = sockets[#sockets]
saved_socket:ready()
assert(decode_last(saved_socket, 0).password == persisted_secret)
local automatic_settings_offset = #table.concat(saved_socket.sent)
saved_socket:read(login_success)
assert(api.GetAccount().state == "logged_in")
assert(decode_last(saved_socket, automatic_settings_offset).action == "settings.get")
assert(api.GetRemoteSettings().state == "loading")
assert(api.Disconnect())
-- Changing the endpoint disables use of the stored login. Returning to
-- the matching endpoint makes it available again, without sending it to
-- the intervening endpoint or changing its saved flag.
assert(api.SetServer("127.0.0.1", 6737))
prefs = api.GetAccountSettings()
assert(prefs.saved and not prefs.matches_server and not prefs.auto_login and not prefs.username)
assert(not api.SetAutoLogin(true))
assert(api.Connect())
saved_socket = sockets[#sockets]
saved_socket:ready()
assert(#saved_socket.sent == 0 and not api.Login())
assert(api.Disconnect() and api.ResetServer())
assert(api.GetAccountSettings().auto_login)
-- Clearing saved credentials turns off automatic login, but does not
-- disconnect the current socket or log out an active account.
assert(api.Connect())
saved_socket = sockets[#sockets]
saved_socket:ready()
saved_socket:read(login_success)
command("account", "clear")
assert(api.GetAccount().state == "logged_in" and api.Status().state == "connected")
assert(not api.GetAccountSettings().saved and saved.account_v1 == "")
assert(not api.GetAccountSettings().auto_login)
assert(api.Logout())
saved_socket:read(logout_success)
assert(not api.Login())
env.ProcessEvent("UNLOAD_INTERFACE", {})
assert(not api.SetCredentials("LocalPilot", "test password"))
assert(not api.ClearCredentials() and not api.SetAutoLogin(true))
game_connected, character, character_name = false, 0, nil
reload()
assert(not api.GetAccountSettings().saved and not api.GetAccountSettings().auto_login)
env.ProcessEvent("UNLOAD_INTERFACE", {})
saved.auto_connect_v1, saved.account_v1 = "0", "127.0.0.1:6736|LocalPilot|bad|1"
reload()
assert(not api.GetAccountSettings().saved and not api.GetAccountSettings().auto_login)
assert(messages[#messages] == orange .. red .. " Invalid saved game credentials; automatic login off" .. white)
assert(api.ClearCredentials())
assert(saved.account_v1 == "")
assert(not table.concat(messages, "\n"):find(persisted_secret, 1, true))
env.ProcessEvent("UNLOAD_INTERFACE", {})
print("Saved credentials, exact password bytes, write failures, automatic login, no retry, endpoint binding and clearing: PASS")

-- Opting in while a connection is already active starts one login.
-- Remote credentials work only on their explicitly saved endpoint.
saved.server_v1, saved.account_v1 = "127.0.0.1:6736", nil
game_connected, character, character_name = true, 123, "Current Pilot"
reload()
assert(api.SetCredentials("LocalPilot", "test password"))
assert(api.Connect())
local active_socket = sockets[#sockets]
active_socket:ready()
assert(#active_socket.sent == 0)
command("account", "auto", "on")
assert(decode_last(active_socket, 0).password == "test password")
active_socket:read(login_failure)
assert(api.Disconnect())
assert(api.SetServer("remote.example.net", 6736))
assert(not api.GetAccountSettings().matches_server)
assert(api.Connect())
active_socket = sockets[#sockets]
active_socket:ready()
assert(#active_socket.sent == 0 and not api.Login(), "local credentials must not reach remote endpoint")
assert(api.Disconnect())
local remote_password = "remote  game password"
assert(api.SetCredentials("LocalPilot", remote_password))
assert(not api.GetAccountSettings().auto_login)
assert(api.SetAutoLogin(true))
assert(api.Connect())
active_socket = sockets[#sockets]
active_socket:ready()
assert(active_socket.host == "remote.example.net" and active_socket.port == 6736)
local remote_auto = decode_last(active_socket, 0)
assert(remote_auto.action == "account.login" and remote_auto.username == "LocalPilot"
    and remote_auto.password == remote_password and remote_auto.character_name == character_name and remote_auto.vo_character_id == 123)
assert(api.GetAccount().state == "logging_in")
active_socket:read(login_failure)
local remote_offset = #table.concat(active_socket.sent)
env.ProcessEvent("PLAYER_ENTERED_SECTOR", {})
assert(#table.concat(active_socket.sent) == remote_offset and api.GetAccount().state == "logged_out")
assert(api.Login())
assert(decode_last(active_socket, remote_offset).password == remote_password)
active_socket:read(login_success)
assert(api.GetAccount().state == "logged_in")
assert(api.Disconnect())
assert(api.SetServer("other.example.net", 6736))
assert(not api.GetAccountSettings().matches_server and not api.GetAccountSettings().auto_login)
assert(api.Connect())
active_socket = sockets[#sockets]
active_socket:ready()
assert(#active_socket.sent == 0 and not api.Login(), "remote credentials must not reach a different host")
assert(api.Disconnect() and api.SetServer("remote.example.net", 6736))
assert(api.GetAccountSettings().auto_login)
assert(api.Connect())
active_socket = sockets[#sockets]
active_socket:ready()
assert(decode_last(active_socket, 0).password == remote_password)
active_socket:read(login_success)
assert(api.GetAccount().state == "logged_in")
assert(not table.concat(messages, "\n"):find(remote_password, 1, true))
env.ProcessEvent("UNLOAD_INTERFACE", {})
print("Automatic login on active connection, remote login and endpoint binding: PASS")

-- Reload while playing: both saved preferences are available before the
-- first socket connects. A corrupt endpoint cannot use fallback credentials.
saved.server_v1, saved.auto_connect_v1, saved.account_v1 = "127.0.0.1:6736", "1", packed:sub(1, -2) .. "1"
reload(true)
local reloaded_socket = sockets[#sockets]
reloaded_socket:ready()
assert(decode_last(reloaded_socket, 0).password == persisted_secret)
env.ProcessEvent("UNLOAD_INTERFACE", {})
saved.server_v1 = "bad endpoint"
reload()
assert(api.GetAccountSettings().saved and not api.GetAccountSettings().matches_server)
assert(not api.GetAccountSettings().auto_login)
assert(api.Connect())
local fallback_socket = sockets[#sockets]
fallback_socket:ready()
assert(#fallback_socket.sent == 0 and not api.Login())
env.ProcessEvent("UNLOAD_INTERFACE", {})
print("Automatic login on interface reload and invalid endpoint protection: PASS")

-- Server-backed preferences use the same socket and are separate from
-- gkini. They are scoped to the current login, not the configured endpoint.
saved.server_v1, saved.auto_connect_v1, saved.account_v1 = "127.0.0.1:6736", "0", nil
game_connected, character, character_name = true, 123, "Current Pilot"
reload()
assert(api.GetRemoteSettings().state == "not_logged_in")
assert(not api.RefreshRemoteSettings())
command("settings")
assert(messages[#messages] == orange .. white .. " Remote settings: log in to Skynet first" .. white)
command("settings", "refresh")
assert(messages[#messages] == orange .. red .. " Log in to Skynet first" .. white)
command("settings", "set")
assert(messages[#messages] == orange .. red .. " Usage: /skynet settings [status | refresh]" .. white)
assert(api.Connect())
local preference_socket = sockets[#sockets]
preference_socket:ready()
assert(not api.Request({action="settings.get"}, "settings.get_result"))
assert(not api.Request({action="system.ping"}, "settings.get_result"))
assert(not api.Request({action="system.ping"}, "settings.invalidated"))
assert(not api.Request({action="settings.set"}, "settings.set_result"))
assert(not api.Request({action="private.settings.set"}, "private.settings.set_result"))
local invalid_account = wire('{"action":"settings.invalidated","scope":"account"}')
local invalid_character = wire('{"action":"settings.invalidated","scope":"character"}')
local preferences_request = wire('{"action":"settings.get"}')
local standings_request = wire('{"action":"standing.list"}')
local standings_denied = wire('{"action":"standing.list_result","ok":0,"error":"Confirmed alliance membership required"}')
local function deny_standings(socket)
    local sent = table.concat(socket.sent)
    assert(sent:sub(-#standings_request) == standings_request)
    socket:read(standings_denied)
    assert(api.GetStandings().state == "unavailable" and api.Status().pending == 0)
end

local function preferences_reply(public, alliance, standing, id)
    return wire('{"action":"settings.get_result","ok":1,"character_id":' .. (id or 9)
        .. ',"account":{"show_public_chat":' .. public .. ',"show_alliance_chat":' .. alliance
        .. '},"character":{"show_target_standing":' .. standing .. '}}')
end
preference_socket:read(invalid_account)
preference_socket:read(preferences_reply("1", "1", "1"))
assert(#preference_socket.sent == 0 and api.GetRemoteSettings().state == "not_logged_in")
assert(api.Login("LocalPilot", "test password"))
local preference_offset = #table.concat(preference_socket.sent)
local preference_writes = writes
preference_socket:read(login_success)
assert(table.concat(preference_socket.sent):sub(preference_offset + 1) == preferences_request)
assert(api.GetRemoteSettings().state == "loading" and not api.GetRemoteSettings().account)
assert(last("REMOTE_SETTINGS").state == "loading" and api.Status().pending == 1)
command("settings", "status")
assert(messages[#messages] == orange .. white .. " Remote settings: loading" .. white)
preference_socket:read(preferences_reply("0", "true", "false"))
deny_standings(preference_socket)
local current = api.GetRemoteSettings()
assert(current.state == "ready" and current.character_id == 9)
assert(current.account.show_public_chat == false and current.account.show_alliance_chat == true
    and current.character.show_target_standing == false)
assert(last("REMOTE_SETTINGS").character.show_target_standing == false)
current.account.show_public_chat = true
last("REMOTE_SETTINGS").character.show_target_standing = true
assert(api.GetRemoteSettings().account.show_public_chat == false
    and api.GetRemoteSettings().character.show_target_standing == false)
command("settings")
assert(messages[#messages-4] == orange .. white .. " Account settings:" .. white)
assert(messages[#messages-3] == orange .. white .. " Show public chat: off" .. white)
assert(messages[#messages-2] == orange .. white .. " Show alliance chat: on" .. white)
assert(messages[#messages-1] == orange .. white .. " Character settings:" .. white)
assert(messages[#messages] == orange .. white .. " Show target standing: off" .. white)
assert(writes == preference_writes and api.Status().pending == 0)
-- An unsolicited snapshot or unsupported event scope cannot change state.
preference_offset = #table.concat(preference_socket.sent)
preference_socket:read(preferences_reply("1", "1", "1"))
preference_socket:read(wire('{"action":"settings.invalidated","scope":"other"}'))
assert(api.GetRemoteSettings().account.show_public_chat == false)
assert(#table.concat(preference_socket.sent) == preference_offset)

-- Coalesce invalidations received during the same in-flight read. Never
-- publish an earlier response as current when a follow-up is required.
preference_socket:read(invalid_account)
assert(table.concat(preference_socket.sent):sub(preference_offset + 1) == preferences_request)
assert(api.GetRemoteSettings().state == "loading" and not api.GetRemoteSettings().account)
local loading_events = count("REMOTE_SETTINGS")
preference_socket:read(invalid_account .. invalid_character)
assert(count("REMOTE_SETTINGS") == loading_events)
assert(table.concat(preference_socket.sent):sub(preference_offset + 1) == preferences_request)
preference_socket:read(preferences_reply("0", "0", "0"))
assert(count("REMOTE_SETTINGS") == loading_events and api.GetRemoteSettings().state == "loading")
assert(table.concat(preference_socket.sent):sub(preference_offset + 1) == preferences_request .. preferences_request)
preference_socket:read(preferences_reply("1", "0", "1"))
current = api.GetRemoteSettings()
assert(current.state == "ready" and current.account.show_public_chat
    and current.account.show_alliance_chat == false and current.character.show_target_standing)
assert(api.Status().pending == 0 and count("REMOTE_SETTINGS") == loading_events + 1)

-- A background read waits behind any request already sent by an API caller.
assert(api.Request({action="system.ping"}, "system.pong"))
preference_offset = #table.concat(preference_socket.sent)
command("settings", "refresh")
assert(messages[#messages] == orange .. white .. " Settings refresh requested" .. white)
assert(api.GetRemoteSettings().state == "loading" and #table.concat(preference_socket.sent) == preference_offset)
preference_socket:read(pong)
assert(table.concat(preference_socket.sent):sub(preference_offset + 1) == preferences_request)
preference_socket:read(preferences_reply("1", "1", "1", 99))
assert(api.GetRemoteSettings().state == "error" and not api.GetRemoteSettings().account)
assert(api.Status().state == "connected")
assert(messages[#messages] == orange .. red .. " Settings refresh failed: Invalid settings reply" .. white)
assert(api.RefreshRemoteSettings())
preference_socket:read(wire('{"action":"settings.get_result","ok":0,"error":"test"}'))
assert(api.GetRemoteSettings().state == "error" and api.Status().state == "connected")
assert(api.RefreshRemoteSettings())
preference_socket:read(preferences_reply("2", "1", "1"))
assert(api.GetRemoteSettings().state == "error")
assert(api.RefreshRemoteSettings())
preference_socket:read(preferences_reply("1", "1", "0"))
assert(api.GetRemoteSettings().state == "ready")
print("Remote settings automatic read, safe copies, command output, scopes, coalescing, validation and recovery: PASS")

-- Logout while a read is pending: the server may never send the old reply.
-- Retire that request on logout completion, so no stale timer can close
-- the socket or modify preferences for a subsequent login.
assert(api.RefreshRemoteSettings())
local preference_timer = timers[#timers]
assert(api.Logout())
assert(api.GetRemoteSettings().state == "not_logged_in" and last("REMOTE_SETTINGS").state == "not_logged_in")
preference_socket:read(logout_success)
assert(api.Status().state == "connected" and api.Status().pending == 0 and preference_timer.killed)
preference_timer:fire()
assert(api.Status().state == "connected")
assert(api.Login("LocalPilot", "test password"))
local another_login = wire('{"action":"account.login_result","ok":1,"player":{"id":7,"username":"LocalPilot"},"character":{"id":15,"player_id":7,"name":"Current Pilot","vo_character_id":123}}')
preference_socket:read(another_login)
assert(api.GetRemoteSettings().state == "loading" and api.GetRemoteSettings().character_id == 15)
preference_timer:fire()
preference_socket:read(preferences_reply("1", "1", "0", 15))
deny_standings(preference_socket)
assert(api.GetRemoteSettings().state == "ready" and api.GetRemoteSettings().character_id == 15)
-- Rejected logout queues a fresh read. A reply while logging out is not
-- used to repopulate the cache.
assert(api.RefreshRemoteSettings())
assert(api.Logout())
preference_socket:read(preferences_reply("0", "0", "0", 15))
assert(api.GetRemoteSettings().state == "not_logged_in")
preference_offset = #table.concat(preference_socket.sent)
preference_socket:read(wire('{"action":"account.logout_result","ok":0}'))
assert(api.GetRemoteSettings().state == "loading")
assert(table.concat(preference_socket.sent):sub(preference_offset + 1) == preferences_request)
preference_socket:read(preferences_reply("1", "0", "1", 15))
deny_standings(preference_socket)
assert(api.GetRemoteSettings().state == "ready")
-- Read timeout uses the existing connection timeout policy.
assert(api.RefreshRemoteSettings())
timers[#timers]:fire()
assert(api.Status().state == "disconnected" and api.GetRemoteSettings().state == "not_logged_in")
assert(last("STATE").reason == "request timed out: settings.get")
assert(last("REMOTE_SETTINGS").state == "not_logged_in")
assert(writes == preference_writes)
print("Remote settings logout cancellation, rejected logout, character isolation and timeout: PASS")

-- Login listeners may start their own RPC, and settings synchronization
-- must wait until it completes. Automatic login uses the same path.
assert(api.Connect())
preference_socket = sockets[#sockets]
preference_socket:ready()
env.RegisterEvent({SKYNET_CLIENT_ACCOUNT = function(_, _, data)
    if data.state == "logged_in" then assert(api.Request({action="system.ping"}, "system.pong")) end
end}, "SKYNET_CLIENT_ACCOUNT")
assert(api.Login("LocalPilot", "test password"))
preference_offset = #table.concat(preference_socket.sent)
preference_socket:read(login_success)
assert(table.concat(preference_socket.sent):sub(preference_offset + 1) == ping)
preference_socket:read(pong)
assert(table.concat(preference_socket.sent):sub(preference_offset + 1) == ping .. preferences_request)
preference_socket:read(preferences_reply("1", "1", "1"))
deny_standings(preference_socket)
env.RegisterEvent({SKYNET_CLIENT_REMOTE_SETTINGS = function(_, _, data)
    if data.state == "loading" then api.Disconnect() end
end}, "SKYNET_CLIENT_REMOTE_SETTINGS")
preference_offset = #table.concat(preference_socket.sent)
preference_socket:read(invalid_account)
assert(api.Status().state == "disconnected" and api.GetRemoteSettings().state == "not_logged_in")
assert(#table.concat(preference_socket.sent) == preference_offset)
env.ProcessEvent("UNLOAD_INTERFACE", {})
print("Remote settings defer behind login listener RPC and reentrant disconnect: PASS")

-- A complete standing cache belongs to this login, and uses permanent VO
-- IDs, not Skynet IDs or display names. No partial list is ever readable.
reload()
local function json_wire(value)
    local payload, err = json.encode(value)
    assert(payload, err)
    return wire(payload)
end
local function row(id, name, base, expiry, note)
    return {vo_character_id = id, name = name, standing = base or json.null,
        note = note or "", warranty_expires_at = expiry}
end
local function standing_page(revision, records, next_after, alliance_id, server_time)
    records[0] = #records
    return json_wire({action = "standing.list_result", ok = 1,
        alliance_id = alliance_id or 5, revision = revision, server_time = server_time or 1000000,
        records = records, next_after = next_after or json.null})
end
local function standing_change(revision, id, record, alliance_id, server_time)
    return json_wire({action = "standing.changed", alliance_id = alliance_id or 5,
        revision = revision, server_time = server_time or 1000000,
        vo_character_id = id, record = record or json.null})
end
local invalid_standings = wire('{"action":"standing.invalidated"}')
assert(api.GetStandings().state == "not_logged_in" and not api.RefreshStandings())
assert(not api.GetStanding(98765))
assert(not api.Request({action="standing.list"}, "standing.list_result"))
assert(not api.Request({action="system.ping"}, "standing.list_result"))
assert(not api.Request({action="system.ping"}, "standing.changed"))
assert(not api.Request({action="system.ping"}, "standing.invalidated"))

assert(api.Connect())
local standing_socket = sockets[#sockets]
standing_socket:ready()
assert(api.Login("LocalPilot", "test password"))
local start = #table.concat(standing_socket.sent)
standing_socket:read(login_success)
assert(api.GetStandings().state == "loading" and last("STANDINGS").character_id == 9)
assert(table.concat(standing_socket.sent):sub(start + 1) == preferences_request)
standing_socket:read(preferences_reply("1", "1", "1"))
assert(table.concat(standing_socket.sent):sub(start + 1) == preferences_request .. standings_request)
assert(api.Status().pending == 1)

-- A concurrent edit invalidates a partial revision, including a page
-- already in flight. Old pages cannot become the new collection.
local first_page = {}
for i = 1, 16 do first_page[i] = row(i, "Pilot " .. i, "ally") end
start = #table.concat(standing_socket.sent)
standing_socket:read(standing_page(7, first_page, 16))
local next_page = decode_last(standing_socket, start)
assert(next_page.action == "standing.list" and next_page.after == 16 and next_page.revision == 7)
assert(api.GetStandings().state == "loading" and not api.GetStanding(1))
start = #table.concat(standing_socket.sent)
standing_socket:read(standing_change(8, 1, row(1, "Pilot 1", "kos")))
standing_socket:read(invalid_standings .. invalid_standings)
assert(#table.concat(standing_socket.sent) == start and api.GetStandings().state == "loading")
standing_socket:read(standing_page(7, {row(17, "Old pilot", "ally")}))
assert(table.concat(standing_socket.sent):sub(start + 1) == standings_request)
assert(api.GetStandings().state == "loading" and not api.GetStanding(17))

-- The next two pages are consistent, numeric and complete. Same display
-- name, different IDs: one is protected, the other is a separate ally.
first_page[1] = row(1, "Same Name", "kos", 1000060, "Bought protection")
game_time = 1000
start = #table.concat(standing_socket.sent)
standing_socket:read(standing_page(8, first_page, 16))
next_page = decode_last(standing_socket, start)
assert(next_page.after == 16 and next_page.revision == 8)
standing_socket:read(standing_page(8, {row(17, "Same Name", "ally")}))
local snap = api.GetStandings()
assert(snap.state == "ready" and snap.count == 17 and snap.revision == 8
    and snap.alliance_id == 5 and snap.character_id == 9 and snap.server_time == 1000000)
assert(last("STANDINGS").count == 17 and api.Status().pending == 0)
snap.count, last("STANDINGS").revision = 0, 999
assert(api.GetStandings().count == 17 and api.GetStandings().revision == 8)
local protected = api.GetStanding(1)
assert(protected.standing == "kos" and protected.effective_standing == "protected"
    and protected.warranty_remaining_seconds == 60)
assert(api.GetStanding(17).effective_standing == "ally")
assert(api.GetStanding(98765) == nil and select(2, api.GetStanding(98765)) == nil)
assert(select(2, api.GetStanding("1")) == "Invalid VO character ID")
protected.standing = "ally"
assert(api.GetStanding(1).standing == "kos")
game_time = 21000
assert(api.GetStanding(1).warranty_remaining_seconds == 40)
game_time = 61000
assert(api.GetStanding(1).warranty_remaining_seconds == 0 and api.GetStanding(1).effective_standing == "kos")
game_time = 500 -- clock moved backwards; no live claim until re-anchored
assert(api.GetStanding(1).effective_standing == nil)
game_time = 90000
assert(api.GetStanding(1).effective_standing == nil)
print("Standing cache login, paging, invalidations, ID isolation, copied records and warranty time: PASS")

-- Apply only the next revision and handle a tombstone by ID.
game_time = 100000
standing_socket:read(standing_change(9, 1, row(1, "Same Name", "kos", 1000060, "Bought protection")))
assert(api.GetStanding(1).effective_standing == "protected" and api.GetStandings().revision == 9)
standing_socket:read(standing_change(8, 1, row(1, "Wrong name", "ally")))
assert(api.GetStanding(1).name == "Same Name" and api.GetStandings().revision == 9)
standing_socket:read(standing_change(10, 17, nil))
assert(api.GetStandings().count == 16 and not api.GetStanding(17))
target_name, target_id, radar_players, radar_names = "Same Name", 1, {1}, {[1] = "Same Name"}
start = #table.concat(standing_socket.sent)
command("standing")
assert(messages[#messages]:find("ready (16 records, revision 10)", 1, true))
command("standing", "target")
assert(messages[#messages-2]:find("Standing: PROTECTED", 1, true))
assert(messages[#messages]:find("60 seconds remaining", 1, true))
assert(#table.concat(standing_socket.sent) == start)
-- A missing or ambiguous target must never produce an edit or lookup.
radar_players, radar_names[17] = {1,17}, "Same Name"
command("standing", "set", "ally")
assert(messages[#messages]:find("Target ID could not be confirmed", 1, true))
assert(#table.concat(standing_socket.sent) == start)
radar_players = {1}
command("standing", "set", "kos", "New", "note")
local edit = decode_last(standing_socket, start)
assert(edit.action == "standing.set" and edit.vo_character_id == 1 and edit.name == "Same Name"
    and edit.standing == "kos" and edit.note == "New note")
standing_socket:read(standing_change(11, 1, row(1, "Same Name", "kos", 1000060, "New note")))
standing_socket:read(wire('{"action":"standing.set_result","ok":1,"alliance_id":5,"revision":11}'))
assert(messages[#messages]:find("Standing saved", 1, true) and api.GetStanding(1).note == "New note")
start = #table.concat(standing_socket.sent)
command("warranty", "grant", "1.5")
assert(#table.concat(standing_socket.sent) == start)
command("warranty", "grant", "120")
edit = decode_last(standing_socket, start)
assert(edit.action == "warranty.grant" and edit.vo_character_id == 1
    and edit.name == "Same Name" and edit.duration_seconds == 120)
standing_socket:read(wire('{"action":"warranty.grant_result","ok":1,"alliance_id":5,"revision":12}'))
standing_socket:read(standing_change(12, 1, row(1, "Same Name", "kos", 1000180, "New note")))
assert(api.GetStanding(1).warranty_remaining_seconds == 180)
start = #table.concat(standing_socket.sent)
command("standing", "remove")
edit = decode_last(standing_socket, start)
assert(edit.action == "standing.remove" and edit.vo_character_id == 1 and edit.name == nil)
standing_socket:read(standing_change(13, 1, row(1, "Same Name", nil, 1000180)))
standing_socket:read(wire('{"action":"standing.remove_result","ok":1,"alliance_id":5,"revision":13}'))
assert(not api.GetStanding(1).standing and api.GetStanding(1).effective_standing == "protected")
start = #table.concat(standing_socket.sent)
command("warranty", "revoke")
edit = decode_last(standing_socket, start)
assert(edit.action == "warranty.revoke" and edit.vo_character_id == 1)
standing_socket:read(standing_change(14, 1, nil))
standing_socket:read(wire('{"action":"warranty.revoke_result","ok":1,"alliance_id":5,"revision":14}'))
assert(not api.GetStanding(1) and api.GetStandings().count == 15)
print("Standing cache changes, tombstones, local target output, and confirmed target writes: PASS")

-- A gap, mismatch, denied read, or malformed page must clear the cache.
-- The client never keeps private old data after an access change.
start = #table.concat(standing_socket.sent)
standing_socket:read(standing_change(16, 2, row(2, "Pilot 2", "kos")))
assert(api.GetStandings().state == "loading" and not api.GetStanding(2))
assert(table.concat(standing_socket.sent):sub(start + 1) == standings_request)
standing_socket:read(standing_page(16, {row(2, "Pilot 2", "kos")}))
assert(api.GetStanding(2).standing == "kos")
standing_socket:read(standing_change(17, 2, row(3, "Wrong ID", "kos")))
assert(api.GetStandings().state == "loading" and not api.GetStanding(2))
standing_socket:read(standing_page(17, {row(2, "Pilot 2", "kos"),row(2, "Duplicate", "ally")}))
assert(api.GetStandings().state == "error" and not api.GetStanding(2) and api.Status().pending == 0)
assert(api.RefreshStandings())
standing_socket:read(standing_page(18, {row(2, "New Pilot", "ally")}))
assert(api.GetStandings().state == "ready")
standing_socket:read(invalid_standings)
assert(api.GetStandings().state == "loading" and not api.GetStanding(2))
standing_socket:read(wire('{"action":"standing.list_result","ok":0,"error":"Alliance permission required: standing_read"}'))
assert(api.GetStandings().state == "unavailable" and api.Status().pending == 0)
standing_socket:read(invalid_standings)
standing_socket:read(standing_page(1, {row(2, "Other alliance Pilot", "neutral")}, nil, 6))
assert(api.GetStandings().alliance_id == 6 and api.GetStanding(2).standing == "neutral")
-- A foreign-alliance event invalidates the snapshot, not just one record.
standing_socket:read(standing_change(2, 2, row(2, "Wrong", "kos"), 5))
assert(api.GetStandings().state == "loading" and not api.GetStanding(2))
standing_socket:read(standing_page(1, {}, nil, 6))
assert(api.GetStandings().count == 0)
-- Explicit refresh defers behind unrelated requests.
assert(api.Request({action="system.ping"}, "system.pong"))
start = #table.concat(standing_socket.sent)
command("standing", "refresh")
assert(#table.concat(standing_socket.sent) == start and api.GetStandings().state == "loading")
standing_socket:read(pong)
assert(table.concat(standing_socket.sent):sub(start + 1) == standings_request)
local standing_timer = timers[#timers]
assert(api.Logout())
assert(api.GetStandings().state == "not_logged_in" and not api.GetStanding(2))
assert(last("STANDINGS").state == "not_logged_in")
standing_socket:read(logout_success)
assert(api.Status().pending == 0 and standing_timer.killed)
standing_timer:fire()
assert(api.Status().state == "connected")
assert(api.Login("LocalPilot", "test password"))
standing_socket:read(another_login)
standing_socket:read(preferences_reply("1", "1", "1", 15))
standing_socket:read(standing_page(1, {row(3, "New login", "ally")}, nil, 7))
assert(api.GetStandings().character_id == 15 and api.GetStandings().alliance_id == 7 and not api.GetStanding(2))
assert(api.GetStanding(3).standing == "ally")
assert(api.RefreshStandings())
timers[#timers]:fire()
assert(api.GetStandings().state == "not_logged_in" and not api.GetStanding(3))
assert(api.Status().state == "disconnected" and last("STATE").reason == "request timed out: standing.list")
assert(writes == preference_writes)
target_name, target_id, radar_players, radar_names = nil, nil, {}, {}
env.ProcessEvent("UNLOAD_INTERFACE", {})
print("Standing cache revision gaps, malformed pages, permission denial, identity isolation and timeout: PASS")

-- Clock access is optional in the VO sandbox. A full cache remains useful
-- even when the clock API throws or is unavailable.
reload()
assert(api.Connect())
standing_socket = sockets[#sockets]
standing_socket:ready()
assert(api.Login("LocalPilot", "test password"))
standing_socket:read(login_success)
standing_socket:read(preferences_reply("1", "1", "1"))
local saved_clock = env.gkmisc
env.gkmisc = nil
standing_socket:read(standing_page(5, first_page, 16))
start = #table.concat(standing_socket.sent)
standing_socket:read(wire('{"action":"standing.list_result","ok":0,"error":"Standings changed; restart list"}'))
assert(table.concat(standing_socket.sent):sub(start + 1) == standings_request)
assert(api.GetStandings().state == "loading" and not api.GetStanding(1))
standing_socket:read(standing_page(6, {row(1, "Same Name", "kos", 1000060)}))
assert(api.GetStandings().state == "ready" and api.GetStandings().estimated_server_time == nil)
assert(api.GetStanding(1).standing == "kos" and api.GetStanding(1).warranty_expires_at == 1000060)
assert(api.GetStanding(1).effective_standing == nil and api.GetStanding(1).warranty_remaining_seconds == nil)
env.gkmisc = saved_clock
-- Reentrant consumers can disconnect before the scheduler sends a refresh.
env.RegisterEvent({SKYNET_CLIENT_STANDINGS = function(_, _, data)
    if data.state == "loading" then api.Disconnect() end
end}, "SKYNET_CLIENT_STANDINGS")
start = #table.concat(standing_socket.sent)
standing_socket:read(invalid_standings)
assert(api.Status().state == "disconnected" and api.GetStandings().state == "not_logged_in")
assert(#table.concat(standing_socket.sent) == start)
env.ProcessEvent("UNLOAD_INTERFACE", {})
print("Standing cache server paging restart, unavailable clock and reentrant disconnect: PASS")

-- Target notices are compact, local, opt-in and limited to known players.
reload()
assert(api.Connect())
standing_socket = sockets[#sockets]
standing_socket:ready()
assert(api.Login("LocalPilot", "test password"))
standing_socket:read(login_success)
standing_socket:read(preferences_reply("1", "1", "0"))
game_time = 1000
standing_socket:read(standing_page(1, {
    row(123, "Current Pilot", "kos"),
    row(10101, "Other Pilot", "kos"),
    row(10102, "Other Ally", "ally"),
}))
assert(api.GetStandings().state == "ready")
local function select_target(name, id)
    target_name, target_id = name, id
    radar_players, radar_names = {}, {}
    if id then radar_players[1], radar_names[id] = id, name end
    env.ProcessEvent("TARGET_CHANGED", {})
end
local function fire_notice()
    local timer = timers[#timers]
    assert(timer.ms == 125 or timer.ms == 175)
    timer:fire()
    return timer
end
local function notice_line(message)
    return orange .. white .. " " .. message .. white
end
local count, timer_count = #messages, #timers
start = #table.concat(standing_socket.sent)
select_target("Other Pilot", 10101)
assert(#messages == count and #timers == timer_count)
command("standing", "target")
assert(messages[#messages-1] == notice_line("Target: Other Pilot"))
assert(messages[#messages] == notice_line("Standing: KOS"))
assert(#table.concat(standing_socket.sent) == start)

-- Turn the preference on while a player is selected.
standing_socket:read(invalid_character)
assert(api.GetRemoteSettings().state == "loading")
select_target("Other Pilot", 10101)
standing_socket:read(preferences_reply("1", "1", "1"))
count, start = #messages, #table.concat(standing_socket.sent)
fire_notice()
assert(#messages == count + 1 and messages[#messages] == notice_line("Other Pilot: KOS"))
select_target("Other Pilot", 10101)
fire_notice()
assert(#messages == count + 1)
assert(#table.concat(standing_socket.sent) == start)
print("Target notices honor character preferences; regular output omits VO IDs: PASS")

-- Coalesce quick target changes and ignore stale timers.
select_target("Other Pilot", 10101)
local stale = timers[#timers]
select_target("Other Ally", 10102)
assert(stale.killed)
stale:fire()
assert(#messages == count + 1)
fire_notice()
assert(#messages == count + 2 and messages[#messages] == notice_line("Other Ally: ALLY"))
count = #messages
standing_socket:read(standing_change(2, 10101, row(10101, "Other Pilot", "ally")))
fire_notice()
assert(#messages == count)
standing_socket:read(standing_change(3, 10102, row(10102, "Other Ally", "kos", 1000060)))
fire_notice()
assert(#messages == count + 1 and messages[#messages] == notice_line("Other Ally: PROTECTED (~60s remaining)"))
game_time = 21000
select_target("Other Ally", 10102)
fire_notice()
assert(#messages == count + 1)
game_time = 61000
select_target("Other Ally", 10102)
fire_notice()
assert(#messages == count + 2 and messages[#messages] == notice_line("Other Ally: KOS"))
assert(#table.concat(standing_socket.sent) == start)

-- Unknown players, self, NPCs, ambiguous names and deselection are silent.
count = #messages
select_target("Unknown Pilot", 10103)
fire_notice()
select_target("Current Pilot", 123)
fire_notice()
fire_notice()
select_target("*NPC", 10104)
fire_notice()
fire_notice()
select_target("Other Ally", 10102)
radar_players[2], radar_names[10101] = 10101, "Other Ally"
fire_notice()
fire_notice()
select_target(nil, nil)
fire_notice()
fire_notice()
assert(#messages == count and #table.concat(standing_socket.sent) == start)
select_target("Other Ally", 10102)
fire_notice()
assert(#messages == count + 1 and messages[#messages] == notice_line("Other Ally: KOS"))
print("Target notices coalesce changes, suppress duplicates and show only confirmed known targets: PASS")

-- Invalidations and lifecycle changes cancel queued notices.
select_target("Other Pilot", 10101)
stale = timers[#timers]
count = #messages
standing_socket:read(invalid_standings)
assert(stale.killed and api.GetStandings().state == "loading")
stale:fire()
assert(#messages == count)
standing_socket:read(standing_page(4, {row(10101, "Other Pilot", "kos")}, nil, 6))
fire_notice()
assert(#messages == count + 1 and messages[#messages] == notice_line("Other Pilot: KOS"))
select_target("Other Pilot", 10101)
stale = timers[#timers]
env.ProcessEvent("SECTOR_CHANGED", {})
assert(stale.killed)
count = #messages
stale:fire()
assert(#messages == count)
select_target("Other Pilot", 10101)
stale = timers[#timers]
assert(api.Logout())
assert(stale.killed)
count = #messages
stale:fire()
assert(#messages == count)
standing_socket:read(logout_success)
env.ProcessEvent("UNLOAD_INTERFACE", {})
print("Target notices cancel on permission refresh, sector change and logout: PASS")

-- A separate live appearance path uses the native faction and guild data
-- for every target. The mock colors are test values, not a VO palette.
env.FactionName = {[1]="Itani", [2]="Serco", [3]="UIT"}
env.FactionColor_RGB = {[1]="mock-blue", [2]="mock-red", [3]="mock-yellow"}
env.rgbtohex = function(value)
    return ({["mock-blue"]="\1271234ab", ["mock-red"]="\127ab3412", ["mock-yellow"]="\127abff12"})[value]
end
local factions = {[123]=3, [10101]=1, [10102]=2}
local guilds = {[123]="ITO", [10101]="TEST", [10102]=""}
env.GetPlayerFaction = function(id) return factions[id] end
env.GetGuildTag = function(id) return guilds[id] end
reload()
assert(api.Connect())
standing_socket = sockets[#sockets]
standing_socket:ready()
start = #table.concat(standing_socket.sent)
assert(api.Login("LocalPilot", "test password"))
local login_with_appearance = decode_last(standing_socket, start)
assert(login_with_appearance.faction_id == 3 and login_with_appearance.guild_tag == "ITO")
assert(login_with_appearance.faction_color == nil and login_with_appearance.faction_name == nil)
standing_socket:read(wire('{"action":"account.login_result","ok":1,"player":{"id":7,"username":"LocalPilot"},"character":{"id":9,"player_id":7,"name":"Current Pilot","vo_character_id":123,"faction_id":3,"guild_tag":"ITO"}}'))
local login_identity = api.GetAccount().character
assert(login_identity.faction_id == 3 and login_identity.guild_tag == "ITO")
login_identity.guild_tag = "CHANGED"
assert(api.GetAccount().character.guild_tag == "ITO")

assert(messages[#messages] == orange .. white .. " Logged in as \127ABFF12[ITO] Current Pilot" .. white)
standing_socket:read(preferences_reply("1", "1", "1"))
standing_socket:read(standing_page(1, {
    row(10101, "Other Pilot", "kos"),
    row(10102, "Other Ally", "ally"),
}))
count, start = #messages, #table.concat(standing_socket.sent)
select_target("Other Pilot", 10101)
fire_notice()
assert(#messages == count + 1)
assert(messages[#messages] == orange .. white .. " \1271234AB[TEST] Other Pilot" .. white .. ": KOS" .. white)
command("standing", "target")
assert(messages[#messages-1] == orange .. white .. " Target: \1271234AB[TEST] Other Pilot" .. white)
assert(messages[#messages] == notice_line("Standing: KOS"))
select_target("Other Ally", 10102)
fire_notice()
assert(messages[#messages] == orange .. white .. " \127AB3412Other Ally" .. white .. ": ALLY" .. white)
assert(#table.concat(standing_socket.sent) == start)
local look = api.GetCharacterAppearance(10101)
assert(look.faction_id == 1 and look.faction_name == "Itani" and look.faction_color == "1234AB" and look.guild_tag == "TEST")
look.guild_tag = "CHANGED"
assert(api.GetCharacterAppearance(10101).guild_tag == "TEST")
assert(not api.GetCharacterAppearance("10101"))
assert(api.GetCharacterAppearance(10102).guild_tag == "")
api.PrintCharacter("", "Remote Pilot", {faction_id=1, guild_tag="ITO"}, ": ALLY")
assert(messages[#messages] == orange .. white .. " \1271234AB[ITO] Remote Pilot" .. white .. ": ALLY" .. white)
guilds[123] = nil
assert(api.GetCharacterAppearance(123).guild_tag == "")
guilds[123] = "ITO"
assert(api.GetCharacterAppearance(555).faction_color == nil)
command("test", "faction")
assert(messages[#messages-6] == notice_line("Faction 1 (Itani): 1234AB"))
assert(messages[#messages-5] == notice_line("Faction 2 (Serco): AB3412"))
assert(messages[#messages-4] == notice_line("Faction 3 (UIT): ABFF12"))
assert(messages[#messages-3] == notice_line("Current character faction: 3"))
assert(messages[#messages-2] == orange .. white .. " Current character: \127ABFF12[ITO] Current Pilot" .. white)
assert(messages[#messages-1] == notice_line("Skynet saved faction: 3"))
assert(messages[#messages] == notice_line("Skynet saved guild: ITO"))
assert(#table.concat(standing_socket.sent) == start)

-- Unknown and malformed native values never break output. Arbitrary
-- color escapes or controls in untrusted names/tags/suffixes are inert.
env.rgbtohex = function() return "\127123456\127FF0000" end
guilds[10101] = "BAD\127FF0000"
look = api.GetCharacterAppearance(10101)
assert(look.faction_color == nil and look.guild_tag == nil)
api.PrintCharacter("Target: ", "Pilot\nName\127FF0000", look, ": KOS\r")
assert(messages[#messages] == notice_line("Target: Pilot Name FF0000: KOS "))
api.PrintCharacter("", "Pilot", {faction_color="ZZZZZZ", guild_tag="[BAD]"}, ": ALLY")
assert(messages[#messages] == notice_line("Pilot: ALLY"))
env.GetPlayerFaction = function() error("unavailable") end
guilds[10101] = "TAG"
look = api.GetCharacterAppearance(10101)
assert(look.faction_color == nil and look.guild_tag == "TAG")
api.PrintCharacter("", "Pilot", look, ": KOS")
assert(messages[#messages] == notice_line("[TAG] Pilot: KOS"))
env.GetGuildTag = function() error("unavailable") end
look = api.GetCharacterAppearance(10101)
assert(look.guild_tag == nil and look.faction_id == nil)
env.ProcessEvent("UNLOAD_INTERFACE", {})
print("Native faction colors and guild tags, API copies and safe white fallback: PASS")

-- Local-player faction and guild can be available before ID-indexed
-- player info is ready. Prefer VO's own no-argument lookup for login.
env.GetPlayerFaction = function(id) if id == nil then return 3 end end
env.GetGuildTag = function(id) if id == nil then return "ITO" end end
reload()
assert(api.Connect())
standing_socket = sockets[#sockets]
standing_socket:ready()
start = #table.concat(standing_socket.sent)
assert(api.Login("LocalPilot", "test password"))
local self_login = decode_last(standing_socket, start)
assert(self_login.faction_id == 3 and self_login.guild_tag == "ITO")
assert(api.GetCharacterAppearance(10101).faction_id == nil)
env.ProcessEvent("UNLOAD_INTERFACE", {})
print("Local appearance does not depend on the radar list: PASS")

-- Incoming chat display preferences never suppress the MESSAGE event.
-- Test both channels, settings refresh, disabled output and safe names.
env.rgbtohex = function(value)
    return ({["mock-blue"]="\1271234ab", ["mock-red"]="\127ab3412", ["mock-yellow"]="\127abff12"})[value]
end
reload()
assert(api.Connect())
local chat_socket = sockets[#sockets]
chat_socket:ready()
assert(api.Login("LocalPilot", "test password"))
chat_socket:read(login_success)
local received_chat = {}
env.RegisterEvent({SKYNET_CLIENT_MESSAGE = function(_, _, data)
    if data.action == "chat.message" then received_chat[#received_chat+1] = data.message end
end}, "SKYNET_CLIENT_MESSAGE")
local function receive_chat(channel, expected)
    local lines, delivered = #messages, #received_chat
    chat_socket:read(wire('{"action":"chat.message","channel":"' .. channel
        .. '","text":"Hello!","sender":{"id":42,"name":"Remote Pilot","faction_id":1,"guild_tag":"ITO","faction_color":"FF0000"}}'))
    assert(#received_chat == delivered + 1)
    assert(received_chat[#received_chat].channel == channel and received_chat[#received_chat].text == "Hello!")
    if expected then
        assert(#messages == lines + 1 and messages[#messages] == expected)
    else
        assert(#messages == lines)
    end
end
local public_color, alliance_color = "\127c8a2ff", "\12700ffff"
local public_chat_line = public_color .. "[Public] \1271234AB[ITO] Remote Pilot" .. public_color .. ": Hello!" .. white
local alliance_chat_line = alliance_color .. "[Alliance] \1271234AB[ITO] Remote Pilot" .. alliance_color .. ": Hello!" .. white
receive_chat("public") -- preferences loading
receive_chat("alliance")
chat_socket:read(preferences_reply("1", "0", "1"))
deny_standings(chat_socket)
receive_chat("public", public_chat_line)
receive_chat("alliance")
-- Outgoing chat uses the same authenticated connection. Never claim
-- sender or alliance identity, and do not echo a local duplicate.
local chat_start = #table.concat(chat_socket.sent)
command("chat", "public", "a", "multi-word", "message")
local sent_chat = decode_last(chat_socket, chat_start)
assert(sent_chat.action == "chat.send" and sent_chat.channel == "public"
    and sent_chat.text == "a multi-word message" and sent_chat.sender == nil and sent_chat.alliance_id == nil)
assert(not api.SendChat("alliance", "another message while pending"))
chat_socket:read(wire('{"action":"chat.send_result","ok":1}'))
assert(not api.SendChat("native", "message"))
assert(not api.SendChat("public", "   "))
assert(not api.SendChat("public", "bad\nline"))
assert(not api.SendChat("public", string.rep("x", 513)))
chat_start = #table.concat(chat_socket.sent)
assert(api.SendChat("alliance", "private multi-word message"))
sent_chat = decode_last(chat_socket, chat_start)
assert(sent_chat.action == "chat.send" and sent_chat.channel == "alliance"
    and sent_chat.text == "private multi-word message")
chat_socket:read(wire('{"action":"chat.send_result","ok":0,"error":"Confirmed alliance membership required"}'))
assert(messages[#messages] == orange .. red .. " Chat rejected: Confirmed alliance membership required" .. white)
receive_chat("unknown")
chat_socket:read(invalid_account)
receive_chat("public") -- old permissions are no longer current
chat_socket:read(preferences_reply("0", "1", "1"))
receive_chat("public")
receive_chat("alliance", alliance_chat_line)
chat_socket:read(invalid_account)
chat_socket:read(preferences_reply("0", "0", "1"))
receive_chat("public")
receive_chat("alliance")
chat_socket:read(invalid_account)
chat_socket:read(preferences_reply("1", "1", "1"))
receive_chat("public", public_chat_line)
receive_chat("alliance", alliance_chat_line)
local previous_lines, previous_delivered = #messages, #received_chat
chat_socket:read(wire('{"action":"chat.message","channel":"public","text":"A\\nB\\u007fFF0000","sender":{"id":43,"name":"Unknown","guild_tag":"[BAD]"}}'))
assert(#received_chat == previous_delivered + 1 and #messages == previous_lines + 1)
assert(messages[#messages] == public_color .. "[Public] " .. white .. "Unknown"
    .. public_color .. ": A B FF0000" .. white)
previous_lines, previous_delivered = #messages, #received_chat
chat_socket:read(wire('{"action":"chat.message","channel":"public","text":"Missing sender"}'))
assert(#received_chat == previous_delivered + 1 and #messages == previous_lines)
chat_socket:read(invalid_account)
chat_socket:read(wire('{"action":"settings.get_result","ok":0,"error":"test"}'))
assert(api.GetRemoteSettings().state == "error")
receive_chat("public")
receive_chat("alliance")
assert(api.Logout())
receive_chat("public")
chat_socket:read(logout_success)
receive_chat("alliance")
env.ProcessEvent("UNLOAD_INTERFACE", {})
print("Public and alliance chat display is independent of event delivery: PASS")

-- The default native adapter starts only while a game character is
-- active, including an interface reload, and respects manual off.
-- No widgets need to exist until the deferred poll finds a screen.
env.iup = {IGNORE = -1, DEFAULT = -2}
for _, name in ipairs({"GetType", "stationtoggle", "Append", "Map", "Refresh", "Detach", "Destroy"}) do
    env.iup[name] = function() error("idle polling must not touch missing widgets") end
end
saved, write_mode = {}, nil
game_connected, character, character_name = false, 0, nil
reload()
assert(#timers == 0)
game_connected, character, character_name = true, 10101, "Local Pilot"
env.ProcessEvent("PLAYER_ENTERED_GAME", {})
assert(#timers == 1 and timers[1].ms == 500)
env.ProcessEvent("PLAYER_ENTERED_GAME", {})
assert(#timers == 1)
local native_poll = timers[1]
command("chat", "native", "off")
assert(native_poll.killed)
native_poll:fire()
env.ProcessEvent("PLAYER_ENTERED_SECTOR", {})
assert(#timers == 1)
env.ProcessEvent("UNLOAD_INTERFACE", {})
reload(false, true)
assert(#timers == 1 and timers[1].ms == 500)
native_poll = timers[1]
env.ProcessEvent("PLAYER_LOGGED_OUT", {})
assert(native_poll.killed)
env.ProcessEvent("UNLOAD_INTERFACE", {})
print("Native chat default startup, reload, manual off and logout: PASS")
