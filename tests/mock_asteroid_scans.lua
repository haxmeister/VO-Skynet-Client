-- Exercise native capture, real framed requests, and the login-scoped queue.
local parser = dofile("Skynet/asteroid_scan.lua")
local text = "Temperature: 10.0 K\nMinerals:\nFerric Ore: 85.5%\nAquean Ore: 14.5%\n"
local mineral_only = "Minerals:\nSilicate Ore: 100.0%\n"
local plain = assert(parser.Parse(mineral_only))
assert(plain.Silicate == 100 and plain.Ferric == nil)
assert(parser.Parse("Minerals:\nFerric Ore: 100%\n").Ferric == 100)
local ores = assert(parser.Parse(text))
assert(ores.Ferric == 85.5 and ores.Aquean == 14.5 and ores.Carbonic == nil)
assert(parser.Parse("\127FFFFFF" .. text:gsub("\n", "\r\n")))
assert(parser.Parse("Temperature: 100 K\nMinerals:\nVanAzek: 98.5%\nDenic: 0%\n").Denic == 0)
for _, bad in ipairs({
    "Ship too far to scan\n", "Cargo Hold Empty\n", "Temperature: 10.0 K\n",
    "Temperature: 10 K\nMinerals:\n", text .. "Cargo\n", text .. "Ferric Ore: 1%\n",
    text .. "Unknown Ore: 1%\n", text .. "Silicate Ore: 101%\n",
    text .. "Silicate Ore: -1%\n", text .. "Silicate Ore: 1\n",
    "Temperature: 10 K\nMinerals:\nFerric Ore: 0%\n",
    "Minerals:\n", "Minerals:\nSilicate Ore: 0%\n", mineral_only .. "Cargo\n", text .. "Object too far\n",
}) do assert(not parser.Parse(bad), bad) end
assert(parser.Capture(text, 2, 42, 5597, 2, 42))
assert(parser.Capture(mineral_only, 2, 42, 5597, 2, 42))
assert(not parser.Capture(text, 2, 42, 5597, 3, 42))
assert(not parser.Capture(text, 2, 42, 5597, 2, 43))
assert(not parser.Capture(text, 2, 0, 5597, 2, 0))
assert(not parser.Capture(text, 2, 42, 0, 2, 42))

local restricted = dofile("tests/restricted_loader.lua")
local json = dofile("JSON/lunajson/adapter.lua")(
    dofile("JSON/lunajson/decoder.lua"), dofile("JSON/lunajson/encoder.lua"))
local framer = dofile("Skynet/u32be.lua")
local sockets_api, sockets = dofile("tests/mock_tcp_socket.lua")()
local handlers, commands, messages, timers, results = {}, {}, {}, {}, {}
local sector, vo_id, connected, node, object = 5597, 123, true, 2, 42
local radar_error, env
local load, globals = restricted({
    TCPSocket = sockets_api, assert = assert,
    print = function(message) messages[#messages + 1] = message end,
    log_print = function(message) messages[#messages + 1] = message end,
    gkini = {ReadString = function(_, _, default) return default end},
    gkmisc = {GetGameTime = function() return 1000 end},
    IsConnected = function() return connected end,
    GetCharacterID = function() return vo_id end,
    GetPlayerName = function() return "Current Pilot" end,
    GetCurrentSectorid = function() return sector end,
    radar = {GetRadarSelectionID = function()
        if radar_error then error("unavailable") end
        return node, object
    end},
    RegisterUserCommand = function(name, fn) commands[name] = fn end,
    RegisterEvent = function(handler, name)
        handlers[name] = handlers[name] or {}
        handlers[name][#handlers[name] + 1] = handler
    end,
    ProcessEvent = function(name, ...)
        if name == "SKYNET_CLIENT_REQUEST_RESULT" then results[#results + 1] = (...) end
        for _, handler in ipairs(handlers[name] or {}) do handler[name](handler, name, ...) end
    end,
    declare = function(name, value) rawset(env, name, value) end,
    Timer = function()
        local timer = {}
        function timer:SetTimeout(delay, fn) self.delay, self.fn = delay, fn end
        function timer:Kill() self.killed = true end
        timers[#timers + 1] = timer
        return timer
    end,
})
env = globals
load("main.lua")
local api = assert(rawget(env, "SkynetClient"))
env.dofile = function() error("late dofile") end
assert(handlers.TARGET_SCANNED and #handlers.TARGET_SCANNED == 1)
local function event(data, n, o) env.ProcessEvent("TARGET_SCANNED", data, n, o) end
local function capture(o, data)
    object = o
    event(data or text, node, object)
end
local socket, offset
local function connect()
    assert(api.Connect())
    socket, offset = sockets[#sockets], 0
    socket:ready()
end
local function reply(msg) socket:read(assert(framer.encode(msg, 65536))) end
local function next_message(action)
    local bytes = table.concat(socket.sent)
    assert(#bytes > offset, "expected " .. action)
    local a, b, c, d = bytes:byte(offset + 1, offset + 4)
    local size = ((a * 256 + b) * 256 + c) * 256 + d
    local message = assert(json.decode(bytes:sub(offset + 5, offset + 4 + size)))
    offset = offset + 4 + size
    assert(message.action == action, "expected " .. action .. ", got " .. tostring(message.action))
    return message
end
local function quiet() assert(#table.concat(socket.sent) == offset, "unexpected wire traffic") end
local function login_start()
    assert(api.Login("User", "test password"))
    next_message("account.login")
    reply('{"action":"account.login_result","ok":1,"player":{"id":7,"username":"User"},'
        .. '"character":{"id":9,"player_id":7,"name":"Current Pilot","vo_character_id":123}}')
    next_message("presence.update")
    reply('{"action":"presence.update_result","ok":1,"sector":' .. sector .. '}')
    next_message("settings.get")
end
local function settings_reply()
    reply('{"action":"settings.get_result","ok":1,"character_id":9,'
        .. '"account":{"show_public_chat":1,"show_alliance_chat":1},"character":{"show_target_standing":1}}')
end
local function standings()
    next_message("standing.list")
    reply('{"action":"standing.list_result","ok":0,"error":"test"}')
    quiet()
end
local function scan(o, where, ferric)
    local m = next_message("asteroid.scan")
    assert(m.object_id == o and m.sector == where and m.ores.Ferric == (ferric or 85.5))
    assert(m.ores.Carbonic == nil)
    for key in pairs(m) do
        assert(key == "action" or key == "sector" or key == "object_id" or key == "ores")
    end
end
local function ack(o, where, scope)
    reply('{"action":"asteroid.scan_result","ok":1,"sector":' .. where
        .. ',"object_id":' .. o .. ',"scope":"' .. scope .. '"}')
end

-- Logged out, stale radar, incomplete scan and mismatched character are silent.
capture(42)
connect()
capture(42); quiet()
assert(not api.Request({action="asteroid.scan"}, "asteroid.scan_result"))
assert(not api.Request({action="system.ping"}, "asteroid.scan_result"))
login_start()
event(text, 2, 99)
capture(42, "Temperature: 10.0 K\n")
radar_error = true; capture(42); radar_error = false
vo_id = 777; capture(42); vo_id = 123
quiet()

-- While another RPC is pending, capture immediately and queue. Mining
-- emits repeated temperature updates, but the composition is unchanged.
capture(42)
capture(42, text:gsub("10.0", "11.0"))
capture(43)
capture(43, "Temperature: 10 K\nMinerals:\nFerric Ore: 100%\n")
quiet()
settings_reply()
scan(42, 5597)
assert(not api.Logout(), "identity operations must wait for scan reply")
capture(44)
capture(44)
quiet()
ack(42, 5597, "public")
commands.skynet("skynet", {"scans"})
assert(table.concat(messages, "\n"):find("Last scan result: saved (public), sector 5597, object 42", 1, true))
scan(43, 5597, 100)
reply('{"action":"asteroid.scan_result","ok":0,"error":"Alliance asteroid write permission required"}')
commands.skynet("skynet", {"scans"})
assert(table.concat(messages, "\n"):find("Last scan result: rejected, sector 5597, object 43 - Alliance asteroid write permission required", 1, true))
scan(44, 5597)
ack(44, 5597, "alliance")
standings()
capture(44); quiet()
assert(table.concat(messages, "\n"):find("Asteroid scan saved (public)", 1, true))
assert(table.concat(messages, "\n"):find("Alliance asteroid write permission required", 1, true))
assert(table.concat(messages, "\n"):find("Asteroid scan saved (alliance)", 1, true))

-- The basic mineral scanner shown in the live game has no temperature
-- line. Its capture must send the exact ore map, and not repeat the write.
capture(70, mineral_only)
local mineral_request = next_message("asteroid.scan")
assert(mineral_request.sector == 5597 and mineral_request.object_id == 70)
assert(mineral_request.ores.Silicate == 100 and mineral_request.ores.Ferric == nil)
ack(70, 5597, "public")
capture(70, mineral_only)
quiet()
commands.skynet("skynet", {"scans"})
assert(table.concat(messages, "\n"):find("Last scan result: saved (public), sector 5597, object 70", 1, true))
assert(messages[#messages]:find("Last scan capture: duplicate", 1, true))
event("Cargo Hold Empty", 2, 71)
quiet()
commands.skynet("skynet", {"scans", "probe"})
assert(table.concat(messages, "\n"):find("Not a mineral scan", 1, true))
assert(table.concat(messages, "\n"):find("Scan text: Cargo Hold Empty", 1, true))

-- The database must never receive a format or target we couldn't confirm.
capture(45, text .. "Unknown Ore: 10%\n")
event(text, 2, 999)
quiet()
-- Same object ID in another sector is a different asteroid. Capture is
-- suppressed during a sector change until SECTOR_LOADED.
sector = 5598
env.ProcessEvent("SECTOR_CHANGED", sector)
next_message("presence.update")
capture(44)
env.ProcessEvent("SECTOR_LOADED")
capture(44)
reply('{"action":"presence.update_result","ok":1,"sector":5598}')
scan(44, 5598)
ack(44, 5598, "public")
quiet()

-- A queued scan retains its own sector/target; no getters at send time.
assert(api.Request({action="system.ping"}, "system.pong"))
next_message("system.ping")
capture(46)
object = 99
reply('{"action":"system.pong"}')
scan(46, 5598)
-- An invalidation discards unsent scans without fabricating a scope.
capture(47)
reply('{"action":"settings.invalidated","scope":"character"}')
ack(46, 5598, "public")
next_message("settings.get")
settings_reply()
quiet()
capture(47)
scan(47, 5598)
reply('{"action":"asteroid.scan_result","ok":1,"sector":5598,"object_id":999,"scope":"public"}')
assert(results[#results].received == false and results[#results].reason == "Invalid asteroid scan reply")
commands.skynet("skynet", {"scans"})
assert(table.concat(messages, "\n"):find("Last scan result: unconfirmed, sector 5598, object 47 - Invalid asteroid scan reply", 1, true))
quiet()

-- A different character appearing before dispatch must not report under
-- the earlier login, and a disconnected queue must never be replayed.
assert(api.Request({action="system.ping"}, "system.pong"))
next_message("system.ping")
capture(48)
vo_id = 777
reply('{"action":"system.pong"}')
quiet()
vo_id = 123
capture(49)
scan(49, 5598)
capture(50)
assert(api.Disconnect())
connect()
login_start()
settings_reply()
standings()
capture(50)
scan(50, 5598)
ack(50, 5598, "public")
assert(api.Logout())
next_message("account.logout")
capture(51)
reply('{"action":"account.logout_result","ok":1}')
quiet()
commands.skynet("skynet", {"scans", "probe"})
assert(table.concat(messages, "\n"):find("Scan event: node", 1, true))
commands.skynet("skynet", {"scans"})
assert(messages[#messages-1]:find("No asteroid scan result in this login yet", 1, true))
-- The queue is bounded, even when a background request stalls. A
-- timeout closes the connection rather than replaying possibly committed data.
login_start()
settings_reply()
standings()
assert(api.Request({action="system.ping"}, "system.pong"))
next_message("system.ping")
for o = 100, 132 do capture(o) end
quiet()
commands.skynet("skynet", {"scans"})
assert(table.concat(messages, "\n"):find("32 queued", 1, true))
reply('{"action":"system.pong"}')
scan(100, 5598)
local timeout_timer = timers[#timers]
assert(timeout_timer.delay == 10000 and not timeout_timer.killed)
timeout_timer.fn()
assert(api.Status().state == "disconnected")
assert(table.concat(messages, "\n"):find("queued scan(s) discarded", 1, true))
assert(table.concat(messages, "\n"):find("Asteroid scan not confirmed", 1, true))
print("Asteroid scans: parsing, native IDs, serialized queue, server scopes, errors, and identity lifecycle: PASS")
