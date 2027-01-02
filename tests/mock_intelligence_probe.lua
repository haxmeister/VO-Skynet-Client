-- Check the command in VO's strict sandbox with read-only native handles.
local restricted = dofile("tests/restricted_loader.lua")
local sockets_api, sockets = dofile("tests/mock_tcp_socket.lua")()
local handles, attrs, logs, messages, commands = {}, {}, {}, {}, {}
local in_game, handlers = false, {}
local native_reads, writes, timers = 0, 0, 0
local function widget(class, title, ...)
    local fields = {...}
    fields.class, fields.title, fields.visible = class, title, "YES"
    local handle = assert(io.tmpfile())
    handles[#handles+1] = {handle, debug.getmetatable(handle)}
    attrs[handle] = fields
    debug.setmetatable(handle, {
        __index = fields,
        __newindex = function() writes = writes + 1; error("native write") end,
    })
    for _, child in ipairs(fields) do attrs[child].parent = handle end
    return handle
end
local api = {
    GetType = function(w) native_reads = native_reads+1; return assert(attrs[w]).class end,
    GetParent = function(w) native_reads = native_reads+1; return assert(attrs[w]).parent end,
}
local env
local run, globals = restricted({
    TCPSocket = sockets_api,
    print = function(s) messages[#messages+1] = s end,
    log_print = function(s) logs[#logs+1] = s end,
    gkini = {ReadString = function(_, _, default) return default end},
    gkmisc = {GetGameTime = function() return 1000 end},
    IsConnected = function() return in_game end,
    GetCharacterID = function() return 123 end,
    GetPlayerName = function() return "Current Pilot" end,
    RegisterUserCommand = function(name, fn) commands[name] = fn end,
    RegisterEvent = function(handler, name) handlers[name] = handler end,
    ProcessEvent = function() end,
    declare = function(name, value) rawset(env, name, value) end,
    Timer = function() timers = timers+1; error("unexpected timer") end,
})
env = globals
run("main.lua")
local command = assert(commands.skynet)
local function probe()
    command("skynet", {"test", "intelligence"})
end
-- The command won't touch the native UI outside the game.
probe()
assert(messages[#messages]:find("Enter the game first", 1, true))
assert(native_reads == 0 and #logs == 0)

-- Standalone function works even without optional globals or native UI.
local lines = {}
run("tests/intelligence_probe.lua")(function(s) lines[#lines+1] = s end)
assert(table.concat(lines, "\n"):find("IUP tree inspection unavailable", 1, true))

local target = widget("label", "Private Player Name")
local hudroot = widget("vbox", nil, target)
local map = widget("canvas", "Private Sector Note")
local nav = widget("vbox", "Navigation", map, widget("button", "Universe"))
local chat = widget("vbox", "Private Chat")
local ship = widget("hbox", nil, nav, chat)
env.HUD = {targetname=target, targetpanel=hudroot}
env.PDAShipTab, env.PDAShipNavigationTab, env.PDAChatArea = ship, nav, chat
env.SystemNotes = {[4] = {name = "Private System Note", [15] = "Private Note"}}
env.iup = api
lines = {}
local survey = run("tests/intelligence_probe.lua")
survey(function(s) lines[#lines+1] = s end)
local output = table.concat(lines, "\n")
assert(output:find("HUD fields: targetname:userdata", 1, true))
assert(output:find("SystemNotes: 1 entries (number -> table)", 1, true))
assert(output:find("nav vbox visible title=Navigation", 1, true))
assert(output:find("nav.1 canvas visible", 1, true))
assert(output:find("nav.2 button visible title=Universe", 1, true))
assert(not output:find("Private", 1, true))
assert(writes == 0 and #sockets == 0)
assert(env.SystemNotes[4][15] == "Private Note")

-- Exercise real command dispatch after entering the game, including the
-- no-late-dofile rule and visible output even when log_print is silent.
in_game = true
handlers.PLAYER_ENTERED_GAME:PLAYER_ENTERED_GAME()
env.dofile = function() error("late dofile") end
local timer_count = timers
local log_count = #logs
env.log_print = function() end -- the real client may silently accept it
probe()
local visible = table.concat(messages, "\n")
assert(messages[#messages]:find("Intelligence probe complete", 1, true))
assert(visible:find("Intelligence probe started", 1, true))
assert(visible:find("nav.1 canvas visible", 1, true))
assert(not visible:find("Private", 1, true))
assert(#logs == log_count and timers == timer_count and #sockets == 0 and writes == 0)
-- No dependency on a logger even when VO rejects its use.
env.log_print = function() error("log unavailable") end
messages = {}
probe()
assert(messages[#messages]:find("Intelligence probe complete", 1, true))
assert(table.concat(messages, "\n"):find("nav.1 canvas visible", 1, true))
assert(writes == 0 and #sockets == 0)
-- If the historical navigation name is absent, locate from the PDA chat.
env.PDAShipNavigationTab, env.PDAShipTab = nil, nil
lines = {}
survey(function(s) lines[#lines+1] = s end)
output = table.concat(lines, "\n")
assert(output:find("nav hbox visible", 1, true))
assert(output:find("nav.1.1 canvas visible", 1, true))
-- No unbounded walk even on a malformed cyclic layout.
attrs[nav][3] = nav
attrs[nav].parent = nav
lines = {}
env.PDAShipNavigationTab = nav
survey(function(s) lines[#lines+1] = s end)
assert(#lines < 100 and writes == 0 and #sockets == 0)

-- Confirm the narrower probe uses the exact navmap parent chain seen
-- in the live screenshots, not a stale handle or an unrelated canvas.
local native_map = widget("navmap", "Private note")
attrs[native_map].mapmode, attrs[native_map].systemid = "SYSTEM", "5"
attrs[native_map].selectedsector = "123"
attrs[native_map].CURRENTID, attrs[native_map].CLICKEDID = "4712", 4713
attrs[native_map].COLOR4712, attrs[native_map].COLOR4713 = "155 220 15", nil
env.GetCurrentSectorid = function() return 4712 end
attrs[native_map].value = "Private value"
local nav_root = widget("hbox", nil, widget("frame", nil,
    widget("hbox", nil, widget("zbox", nil, native_map))))
env.PDAShipNavigationTab = nav_root
local attribute_calls = 0
api.GetAttributes = function(w)
    assert(w == native_map)
    attribute_calls = attribute_calls + 1
    return 'MAPMODE=SYSTEM,NOTE="Private,FALSEKEY=Private",VISIBLE=YES,SELECTEDSECTOR=123'
end
messages = {}
commands.skynet("skynet", {"test", "navmap"})
output = table.concat(messages, "\n")
assert(output:find("PDAShipNavigationTab[1][1][1][1] = navmap", 1, true))
assert(output:find("Tab: visible; map: visible", 1, true))
assert(output:find("Attributes: MAPMODE, NOTE, SELECTEDSECTOR, VISIBLE", 1, true))
assert(output:find("mapmode=SYSTEM", 1, true))
assert(output:find("selectedsector=123", 1, true))
assert(output:find("value=string", 1, true))
assert(output:find("CURRENTID=4712; CLICKEDID=4713", 1, true))
assert(output:find("Game sector ID=4712", 1, true))
assert(output:find("COLOR4712 (game sector): 155 220 15", 1, true))
assert(output:find("COLOR4713 (clicked item): nil", 1, true))
assert(output:find("Navmap probe complete", 1, true))
assert(not output:find("Private", 1, true) and not output:find("FALSEKEY", 1, true))
assert(attribute_calls == 1 and writes == 0 and #sockets == 0)
-- A different attribute representation remains bounded and safe.
api.GetAttributes = function() return {MAPMODE="Private", "VISIBLE", "SYSTEMID"} end
messages = {}
commands.skynet("skynet", {"test", "navmap"})
output = table.concat(messages, "\n")
assert(output:find("Attributes: MAPMODE, SYSTEMID, VISIBLE", 1, true))
assert(not output:find("Private", 1, true))
-- Incorrect native parent rejects the map before any attribute call.
api.GetAttributes = function() attribute_calls = attribute_calls+1 end
attrs[native_map].parent = nil
messages = {}
commands.skynet("skynet", {"test", "navmap"})
assert(table.concat(messages, "\n"):find("Layout differs", 1, true))
assert(attribute_calls == 1 and writes == 0 and #sockets == 0)
for _, data in ipairs(handles) do
    debug.setmetatable(data[1], data[2])
    data[1]:close()
end
print("PASS: read-only intelligence probe, missing globals, bounded traversal, no native writes")
