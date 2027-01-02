-- Exercise the actual plugin, strict VO globals and framed server messages.
local restricted = dofile("tests/restricted_loader.lua")
local json = dofile("JSON/lunajson/adapter.lua")(
    dofile("JSON/lunajson/decoder.lua"), dofile("JSON/lunajson/encoder.lua"))
local framer = dofile("Skynet/u32be.lua")
local sockets_api, sockets = dofile("tests/mock_tcp_socket.lua")()
local handlers, commands, messages, results, timers = {}, {}, {}, {}, {}
local sector, vo_id, connected, getter_calls = 5597, 123, true, 0
local env
local now, scans = 1000, 0
local names = {[123]="Current Pilot", [321]="Visitor", [322]="*Bot", [323]="Mismatch", [324]="Duplicate", [325]="Duplicate", [326]="Duplicate"}
local radar = {0, 123, 321, 322, 323, 324, 325, 326, 321}
local load, globals = restricted({
    TCPSocket = sockets_api,
    assert = assert, log_print = function(message) messages[#messages + 1] = message end,
    print = function(message) messages[#messages + 1] = message end,
    gkini = {ReadString = function(_, _, default) return default end},
    gkmisc = {GetGameTime = function() return now end},
    IsConnected = function() return connected end,
    GetCharacterID = function() return vo_id end,
    GetPlayerName = function(id) return names[id or vo_id] end,
    GetCharacterIDByName = function(name)
        if name == "Visitor" then return 321 elseif name == "Mismatch" then return 333
        elseif name == "*Bot" then return 322 elseif name == "Duplicate" then return 324
        elseif name == "New Pilot" then return 500 end
    end,
    ForEachPlayer = function(fn) scans = scans + 1; for _, id in ipairs(radar) do fn(id) end end,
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
local function login_reply(id, live, batch)
    return '{"action":"account.login_result","ok":1,"player":{"id":7,"username":"User"},'
        .. (live and '"sighting_live":1,' or '')
        .. (batch and '"sighting_batch":1,' or '')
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
local function login(id, live, batch)
    assert(api.Login("User", "test password"))
    next_message("account.login")
    reply(login_reply(id, live, batch))
end
local function background()
    next_message("settings.get")
    reply('{"action":"settings.get_result","ok":0,"error":"test"}')
    next_message("standing.list")
    reply('{"action":"standing.list_result","ok":0,"error":"test"}')
    quiet()
end

local function fire_timer(delay)
    local fired
    for _, timer in ipairs(timers) do
        if timer.delay == delay and not timer.killed and not timer.fired then
            assert(not fired, "multiple scan timers")
            fired = timer
        end
    end
    assert(fired, "expected a scan timer")
    fired.fired = true
    fired.fn()
    return fired
end
local function fire_scan() return fire_timer(250) end
local function access(report, receive, alliance)
    next_message("sighting.access")
    reply('{"action":"sighting.access_result","ok":1,"alliance_id":' .. (alliance or "5")
        .. ',"can_report":' .. report .. ',"can_receive":' .. receive .. '}')
end
local function event(id, alliance, when, name)
    reply('{"action":"sighting.reported","alliance_id":' .. alliance .. ',"vo_character_id":' .. id
        .. ',"name":"' .. name .. '","sector":5597,"sector_name":"Odia M-14","reported_at":' .. when
        .. ',"observer":{"id":10,"name":"Other Pilot"}}')
end
local function report_expected(id, where)
    local message = next_message("sighting.report")
    assert(message.vo_character_id == id and message.sector == where)
    assert(not message.alliance_id and not message.observer)
    return message
end
local function report_ack()
    reply('{"action":"sighting.report_result","ok":1}')
end
local function invalidation(retry)
    reply('{"action":"sighting.invalidated","retry":' .. retry .. '}')
end

assert(api.GetSightings().state == "not_logged_in")
assert(not api.Request({action="sighting.access"}, "sighting.access_result"))
assert(not api.Request({action="sighting.report"}, "sighting.report_result"))
connect()
login(123, true)
update(5597)
assert(api.GetSightings().state == "loading")
env.ProcessEvent("PLAYER_ENTERED_SECTOR", 777)
assert(scans == 0)
quiet()
ack(5597)
next_message("settings.get")
reply('{"action":"settings.get_result","ok":0}')
access(1, 1)
next_message("standing.list")
reply('{"action":"standing.list_result","ok":0}')
assert(api.GetSightings().can_report)
env.ProcessEvent("PLAYER_ENTERED_SECTOR", 1)
env.ProcessEvent("PLAYER_ENTERED_SECTOR", 2)
fire_scan()
assert(scans == 1)
assert(report_expected(321, 5597).name == "Visitor") -- NPC, self, marker, mismatches and all ambiguous names excluded
event(321, 5, 200, "Visitor")
report_ack()
quiet()
assert(#api.GetSightings().sightings == 1)
local data = api.GetSightings()
data.sightings[1].name = "Fake"
data.sightings[1].observer.name = "Fake"
assert(api.GetSightings().sightings[1].name == "Visitor")
assert(api.GetSightings().sightings[1].observer.name == "Other Pilot")
event(555, 6, 201, "Foreign")
event(321, 5, 199, "Older")
assert(#api.GetSightings().sightings == 1 and api.GetSightings().sightings[1].name == "Visitor")
env.ProcessEvent("PLAYER_ENTERED_SECTOR", 321)
fire_scan()
quiet()
cmd("sightings", "probe")
assert(saw("Visitor"))
quiet()
cmd("sightings")
assert(saw("seen by Other Pilot"))

-- A new sector cancels the waiting set. The next contact may only be
-- reported after the location reply. Bursts produce one scan.
names[500] = "New Pilot"
radar = {321, 500}
change(5598)
update(5598)
fire_scan()
quiet()
ack(5598)
local first = next_message("sighting.report")
assert(first.sector == 5598 and (first.vo_character_id == 321 or first.vo_character_id == 500))
-- Before the first RPC finishes, the other queued contact leaves.
radar = {first.vo_character_id}
env.ProcessEvent("PLAYER_LEFT_SECTOR", 500)
fire_scan()
report_ack()
quiet()

-- Receive and report permissions are independent. Invalidation clears
-- cached sightings and pauses any scan, including an already-armed timer.
env.ProcessEvent("PLAYER_ENTERED_SECTOR", 500)
invalidation(0)
assert(api.GetSightings().state == "paused" and #api.GetSightings().sightings == 0)
event(321, 5, 202, "Visitor")
assert(#api.GetSightings().sightings == 0)
invalidation(1)
access(0, 1)
assert(not api.GetSightings().can_report and api.GetSightings().can_receive)
event(321, 5, 203, "Visitor")
assert(#api.GetSightings().sightings == 1)
now = now + 29999
assert(api.GetSightings().sightings[1].age_seconds == 29)
now = now + 1
assert(#api.GetSightings().sightings == 0)
env.ProcessEvent("PLAYER_ENTERED_SECTOR", 500)
quiet()
invalidation(1)
access(1, 0)
radar = {500}
fire_scan()
report_expected(500, 5598)
event(500, 5, 204, "New Pilot")
report_ack()
assert(#api.GetSightings().sightings == 0)
quiet()
-- Old access replies cannot restore permission after invalidation.
invalidation(1)
next_message("sighting.access")
invalidation(0)
reply('{"action":"sighting.access_result","ok":1,"alliance_id":5,"can_report":1,"can_receive":1}')
assert(api.GetSightings().state == "paused")
quiet()
invalidation(1)
access(0, 0, "null")
assert(api.GetSightings().state == "ready" and not api.GetSightings().alliance_id)
quiet()
-- Logout drops both grants. Relogin against an old server is safe.
assert(api.Logout())
next_message("account.logout")
reply('{"action":"account.logout_result","ok":1}')
assert(api.GetSightings().state == "not_logged_in")
login(123)
update(5598)
ack(5598)
background()
assert(api.GetSightings().state == "unsupported")
print("Sightings: event coalescing, identity, acknowledged sectors, permission invalidation, expiry, logout and old server: PASS")

-- Current server: one batch RPC per scan, then a fresh scan/renewal
-- at ten seconds. Keep the older server path above as a regression test.
assert(api.Logout())
next_message("account.logout")
reply('{"action":"account.logout_result","ok":1}')
sector, radar = 5597, {321, 500}
login(123, true, true)
update(5597)
ack(5597)
next_message("settings.get")
reply('{"action":"settings.get_result","ok":0}')
access(1, 1)
next_message("standing.list")
reply('{"action":"standing.list_result","ok":0}')
assert(not api.Request({action="sighting.report_batch"}, "sighting.report_batch_result"))
env.GetPlayerFaction = function(id) return id == 321 and "1" or "3" end
env.GetGuildTag = function(id) return id == 321 and "TAG" or "" end
env.FactionColor_RGB = {[1]="255 0 0", [3]="0 200 100"}
env.rgbtohex = function(rgb)
    return rgb == "255 0 0" and "\127FF0000" or rgb == "0 200 100" and "\12700C864" or nil
end
local function batch_report(count, where)
    local msg = next_message("sighting.report_batch")
    assert(msg.sector == where and msg.players[0] == count and not msg.alliance_id and not msg.observer)
    return msg.players
end
local function batch_ack() reply('{"action":"sighting.report_batch_result","ok":1}') end
-- Alignment is first available on a periodic observation, even if
-- login/sector-load did not provide it.
env.GetSectorAlignment = function() return "3" end
fire_scan()
local location = next_message("presence.update")
assert(location.sector == 5597 and location.sector_faction_id == 3)
quiet()
ack(5597)
local players = batch_report(2, 5597)
assert(players[1].vo_character_id == 321 and players[1].guild_tag == "TAG" and players[1].faction_id == 1)
assert(players[2].vo_character_id == 500 and players[2].faction_id == 3)
batch_ack()
quiet()
now = now + 10000
fire_timer(10000)
players = batch_report(2, 5597)
assert(players[1].vo_character_id == 321 and players[2].vo_character_id == 500)
batch_ack()
quiet()
-- A contact leaves. Only the remaining contact receives a new lease.
radar = {500}
env.ProcessEvent("PLAYER_LEFT_SECTOR", 321)
fire_scan()
quiet()
now = now + 10000
fire_timer(10000)
assert(batch_report(1, 5597)[1].vo_character_id == 500)
batch_ack()
quiet()
-- Empty radar renewals are silent.
radar = {}
now = now + 10000
fire_timer(10000)
quiet()

-- Exercise the real passive HUD command, independent of presence.
local ui = dofile("tests/mock_presence_hud_ui.lua")()
local hud, anchor = ui.hud()
env.HUD, env.iup = hud, ui.api
env.ProcessEvent("HUD_SHOW")
cmd("sightings", "hud", "status")
assert(saw("Sightings HUD: on") and ui.titles(anchor,true):find("No recent sightings",1,true))
local function received(id, stamp, label, observer, extra, sector_id)
    reply('{"action":"sighting.reported","alliance_id":5,"vo_character_id":' .. id
        .. ',"name":"' .. label .. '","sector":' .. (sector_id or 5597)
        .. ',"sector_name":"' .. (sector_id and "Odia A-1" or "Odia M-14") .. '","reported_at":' .. stamp
        .. ',"observer":{"id":' .. observer .. ',"name":"Scout"}' .. (extra or "") .. '}')
end
received(321, 300, "Visitor", 10, ',"guild_tag":"TAG","faction_id":1,"sector_faction_id":3')
now = now + 1000
received(500, 301, "New Pilot", 11)
local body = ui.titles(anchor,true)
assert(body:find("New Pilot",1,true) < body:find("[TAG] Visitor",1,true))
assert(body:find("\127FF0000[TAG] Visitor\127B9F0F0 - \12700C864Odia M-14",1,true))
now = now + 1000
-- A lease renewal keeps the original list position and prior colors,
-- even when a different observer sends no appearance data.
received(321, 302, "Visitor", 12)
assert(#api.GetSightings().sightings == 2 and api.GetSightings().sightings[1].vo_character_id == 500)
body = ui.titles(anchor,true)
assert(body:find("New Pilot",1,true) < body:find("[TAG] Visitor",1,true))
assert(body:find("\127FF0000[TAG] Visitor\127B9F0F0 - \12700C864Odia M-14",1,true))
assert(body:find("\12700C864New Pilot\127B9F0F0 - \12700C864Odia M-14",1,true)) -- verified local fallbacks
-- A real change of sector is a new sighting and moves to the top.
received(321, 303, "Visitor", 12, nil, 5505)
assert(api.GetSightings().sightings[1].vo_character_id == 321)
body = ui.titles(anchor,true)
assert(body:find("[TAG] Visitor",1,true) < body:find("New Pilot",1,true))
assert(body:find(" - \127B9F0F0Odia A-1",1,true)) -- do not carry a different sector's faction

received(321, 299, "Stale", 13)
assert(not ui.titles(anchor,true):find("Stale",1,true))
-- No inbound reports needed for expiry or age updates.
now = now + 29000
fire_timer(1000)
assert(ui.titles(anchor,true):find("Visitor",1,true) and not ui.titles(anchor,true):find("New Pilot",1,true))
assert(ui.titles(anchor,true):find("(29s)",1,true))
now = now + 1000
fire_timer(1000)
assert(ui.titles(anchor,true):find("No recent sightings",1,true) and not ui.titles(anchor,true):find("Visitor",1,true))
-- Self observations remain in the feed but never take up HUD space.
received(123, 304, "Current Pilot", 10)
assert(#api.GetSightings().sightings == 1)
assert(ui.titles(anchor,true):find("No recent sightings",1,true))
assert(not ui.titles(anchor,true):find("Current Pilot",1,true))
-- Clear the HUD and cancel both scan and tick timers on lost access.
received(321, 303, "Visitor", 10)
invalidation(0)
assert(ui.titles(anchor,false) == "")
for _, timer in ipairs(timers) do
    if timer.delay == 1000 or timer.delay == 10000 or timer.delay == 250 then
        assert(timer.killed or timer.fired, "uncanceled sightings timer")
    end
end
cmd("sightings", "hud", "off")
assert(saw("Sightings HUD: off"))
quiet()
assert(api.Disconnect())
ui.finish()
print("Sighting lease batch renewals, independent HUD, most recent order, colors, expiry and permission loss: PASS")
