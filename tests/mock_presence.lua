-- Exercise the actual plugin, strict VO globals and framed server messages.
local restricted = dofile("tests/restricted_loader.lua")
local json = dofile("JSON/lunajson/adapter.lua")(
    dofile("JSON/lunajson/decoder.lua"), dofile("JSON/lunajson/encoder.lua"))
local framer = dofile("Skynet/u32be.lua")
local sockets_api, sockets = dofile("tests/mock_tcp_socket.lua")()
local handlers, commands, messages, results, timers = {}, {}, {}, {}, {}
local sector, vo_id, connected, getter_calls = 5597, 123, true, 0
local env
local load, globals = restricted({
    TCPSocket = sockets_api,
    assert = assert, log_print = function(message) messages[#messages + 1] = message end,
    print = function(message) messages[#messages + 1] = message end,
    gkini = {ReadString = function(_, _, default) return default end},
    gkmisc = {GetGameTime = function() return 1000 end},
    IsConnected = function() return connected end,
    GetCharacterID = function() return vo_id end,
    GetPlayerName = function() return "Current Pilot" end,
    GetCurrentSectorid = function() getter_calls = getter_calls + 1; return sector end,
    RegisterUserCommand = function(name, fn) commands[name] = fn end,
    RegisterEvent = function(handler, name)
        handlers[name] = handlers[name] or {}
        handlers[name][#handlers[name] + 1] = handler
    end,
    ProcessEvent = function(name, ...)
        if name == "SKYNET_CLIENT_REQUEST_RESULT" then
            results[#results + 1] = (...)
        end
        for _, handler in ipairs(handlers[name] or {}) do handler[name](handler, name, ...) end
    end,
    declare = function(name, value) rawset(env, name, value) end,
    Timer = function()
        local timer = {}
        function timer:SetTimeout(_, fn) self.fn = fn end
        function timer:Kill() self.killed = true end
        timers[#timers + 1] = timer
        return timer
    end,
})
env = globals
load("main.lua")
local api = assert(rawget(env, "SkynetClient"))
env.dofile = function() error("late dofile") end
assert(#sockets == 0 and #timers == 0 and getter_calls == 0)
assert(handlers.SECTOR_CHANGED and handlers.SECTOR_LOADED)

local function cmd(...)
    commands.skynet("skynet", {...})
end
local function saw(text)
    return messages[#messages]:find(text, 1, true)
end
local function change(value)
    sector = value
    env.ProcessEvent("SECTOR_CHANGED", value)
    env.ProcessEvent("SECTOR_LOADED")
end
local function login_reply(id)
    return '{"action":"account.login_result","ok":1,"player":{"id":7,"username":"User"},'
        .. '"character":{"id":9,"player_id":7,"name":"Current Pilot","vo_character_id":' .. id .. '}}'
end
local socket, offset
local function connect()
    assert(api.Connect())
    socket, offset = sockets[#sockets], 0
    socket:ready()
end
local function reply(text)
    socket:read(assert(framer.encode(text, 65536)))
end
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
local function quiet()
    assert(#table.concat(socket.sent) == offset, "unexpected wire traffic")
end
local function update(expected)
    local message = next_message("presence.update")
    assert(message.sector == expected and not message.character_id and not message.alliance_id)
    for key in pairs(message) do assert(key == "action" or key == "sector") end
end
local function ack(value)
    reply('{"action":"presence.update_result","ok":1,"sector":' .. tostring(value) .. '}')
end
local function login(id)
    assert(api.Login("User", "test password"))
    next_message("account.login")
    reply(login_reply(id))
end
local function background()
    next_message("settings.get")
    reply('{"action":"settings.get_result","ok":0,"error":"test"}')
    next_message("standing.list")
    reply('{"action":"standing.list_result","ok":0,"error":"test"}')
    quiet()
end

cmd("presence")
assert(saw("Log in to Skynet first"))
cmd("presence", "extra")
assert(saw("Usage: /skynet presence"))
connect()
change(5597)
quiet()
assert(getter_calls == 0)
assert(not api.ListPresence())
assert(not api.Request({action="presence.update", sector=1}, "presence.update_result"))
assert(not api.Request({action="presence.list"}, "presence.list_result"))
assert(not api.Request({action="system.ping"}, "presence.list_result"))
assert(not api.Request({action="system.ping"}, "presence.update_result"))
assert(api.Login("User", "test password"))
next_message("account.login")
change(5597)
quiet()
reply('{"action":"account.login_result","ok":0}')
quiet()
login(123)
update(5597)
change(5597)
quiet()
ack(5597)
background()
change(5597)
quiet()
print("Presence login, strict VO getter, no early or duplicate traffic: PASS")

-- Rapid changes keep only the latest location while an update is pending.
change(5598)
update(5598)
change(5599)
change(5600)
quiet()
ack(5598)
update(5600)
ack(5600)
quiet()
change(5600)
quiet()
-- A return to the confirmed location still needs reporting if the
-- in-flight request changed it on the server.
change(5601)
update(5601)
change(5600)
quiet()
ack(5601)
update(5600)
ack(5600)
quiet()
-- Unknown/invalid values clear an earlier location using JSON null.
change(0)
update(json.null)
ack("null")
change(nil)
change(-1)
change(2147483648)
quiet()
change(12.5)
quiet()
-- The event value can be used directly, even if the getter is unavailable.
local original_getter = env.GetCurrentSectorid
env.GetCurrentSectorid = function() error("temporarily unavailable") end
env.ProcessEvent("SECTOR_CHANGED", 5602)
update(5602)
ack(5602)
env.ProcessEvent("SECTOR_LOADED")
quiet()
env.GetCurrentSectorid = original_getter
sector = 5603
env.ProcessEvent("SECTOR_LOADED")
update(5603)
reply('{"action":"presence.update_result","ok":0,"error":"not allowed"}')
assert(saw("Presence update failed: not allowed"))
quiet() -- no automatic retry
env.ProcessEvent("SECTOR_LOADED")
update(5603)
reply('{"action":"presence.update_result","ok":1,"sector":999}')
assert(saw("invalid presence update reply"))
quiet()
change(5604)
update(5604)
ack(5604)
quiet()
-- A different VO character cannot report to the old Skynet login.
vo_id = 456
change(5605)
quiet()
vo_id = 123
print("Presence coalescing, clear, validation, errors and VO identity isolation: PASS")

-- Reads are explicit and parameter-free, with server permissions enforced.
cmd("presence")
local list = next_message("presence.list")
for key in pairs(list) do assert(key == "action") end
assert(not api.ListPresence())
reply('{"action":"presence.list_result","ok":0,"error":"Permission denied"}')
assert(saw("Presence list failed: Permission denied"))
cmd("presence")
next_message("presence.list")
reply('{"action":"presence.list_result","ok":0,"error":"Confirmed alliance membership required"}')
assert(saw("Confirmed alliance membership required"))
assert(api.ListPresence())
next_message("presence.list")
reply('{"action":"presence.list_result","ok":1,"alliance_id":5,"characters":['
    .. '{"id":9,"name":"Current Pilot","sector":5604,"sector_name":"Odia M-14"},'
    .. '{"id":10,"name":"Other Pilot","sector":9999},'
    .. '{"id":11,"name":"Unknown Pilot","sector":null}]}')
assert(messages[#messages - 3]:find("3 online", 1, true))
assert(messages[#messages - 2]:find("Current Pilot: Odia M-14", 1, true))
assert(messages[#messages - 1]:find("Other Pilot: Sector 9999", 1, true))
assert(saw("Unknown Pilot: Unknown sector"))
assert(results[#results].presence_current and results[#results].received)
cmd("presence")
next_message("presence.list")
reply('{"action":"presence.list_result","ok":1,"characters":[]}')
assert(saw("No alliance characters online"))
cmd("presence")
next_message("presence.list")
reply('{"action":"presence.list_result","ok":1,"characters":[{"name":"Bad","sector":0}]}')
assert(saw("Invalid presence list"))
quiet()
print("Presence command results, unknown sectors, server authorization and malformed rows: PASS")

-- A pending update can complete during logout, but no follow-up leaves
-- the client while logged out. A rejected logout resamples the sector.
change(5606)
update(5606)
assert(api.Logout())
next_message("account.logout")
change(5607)
ack(5606)
quiet()
reply('{"action":"account.logout_result","ok":0}')
update(5607)
ack(5607)
background()
cmd("presence")
next_message("presence.list")
assert(api.Logout())
next_message("account.logout")
reply('{"action":"account.logout_result","ok":1}')
change(5608)
quiet()
assert(not api.ListPresence())
-- A late old list must not be printed or mistaken for a new answer.
login(123)
update(5608)
assert(not api.ListPresence())
reply('{"action":"presence.list_result","ok":0,"error":"Identity or alliance changed; retry"}')
assert(not results[#results].presence_current and not results[#results].received)
assert(results[#results].reason == "login ended")
ack(5608)
background()
cmd("presence")
next_message("presence.list")
reply('{"action":"presence.list_result","ok":1,"characters":[]}')
assert(saw("No alliance characters online"))
quiet()
assert(api.Disconnect())
connect()
login(123)
update(5608) -- same sector, new connection
ack(5608)
background()
env.ProcessEvent("PLAYER_LOGGED_OUT")
assert(api.Status().state == "disconnected")
change(5609)
quiet()
print("Presence rejected logout, late list isolation, reconnect and game logout: PASS")

-- A login without a known sector needs no null report yet. Load events
-- recover when the sector appears; the usual request timeout is retained.
connect()
sector = nil
login(123)
background()
change(5610)
update(5610)
local timeout = timers[#timers]
timeout.fn()
assert(api.Status().state == "disconnected")
connect()
login(123)
update(5610)
timeout.fn()
assert(api.Status().state == "connected")
env.ProcessEvent("UNLOAD_INTERFACE")
assert(api.Status().state == "disconnected")
change(5611)
quiet()
print("Presence initial unknown, request timeout, old timer and unload: PASS")
