-- Check the command in VO's strict sandbox with read-only native handles.
local restricted = dofile("tests/restricted_loader.lua")
local sockets_api, sockets = dofile("tests/mock_tcp_socket.lua")()
local handles, attrs, logs, messages, commands = {}, {}, {}, {}, {}
local in_game, handlers = false, {}
local native_reads, writes, timers = 0, 0, 0
local saved, config_writes, fail_key = {}, 0, nil
local capture_section = "skynet_intelligence_probe"
local function read_ini(section, key, default)
    if section == capture_section then return saved[key] or default end
    return default
end
local function write_ini(section, key, value)
    assert(section == capture_section and key:match("^skynet_intel_"))
    assert(#key + 1 + #value <= 767)
    config_writes = config_writes + 1
    if key == fail_key then return end -- silent failure: must fail readback
    saved[key] = value
end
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
    gkini = {ReadString = read_ini, WriteString = write_ini},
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
assert(writes == 0 and #sockets == 0 and config_writes == 0)

-- Named capture is explicit and isolated; normal commands do not save.
command("skynet", {"test", "intelligence", "invalid"})
assert(config_writes == 0)
command("skynet", {"test", "intelligence", "system", "extra"})
assert(config_writes == 0)
messages = {}
command("skynet", {"test", "intelligence", "system"})
local count = assert(tonumber(saved.skynet_intel_system_count))
assert(count > 0 and count <= 32)
local saved_text = {}
for i = 1, count do
    saved_text[#saved_text+1] = assert(saved[string.format("skynet_intel_system_%02d", i)])
end
saved_text = table.concat(saved_text, " | ")
assert(saved_text:find("nav.1 canvas visible", 1, true))
assert(not saved_text:find("Private", 1, true))
assert(table.concat(messages, "\n"):find("Intelligence capture saved: system", 1, true))
assert(not table.concat(messages, "\n"):find("nav.1 canvas visible", 1, true))
assert(timers == timer_count and writes == 0 and #sockets == 0)
-- Verify multiple named views, multi-chunk splitting, replacement and
-- silent write failure without relying on game UI details.
local capture = run("tests/intelligence_capture.lua")
local big_lines = {}
for i = 1, 10 do big_lines[i] = "Intelligence probe: " .. string.rep("x", 400) .. tostring(i) end
assert(capture("flight", big_lines, read_ini, write_ini) == 10)
assert(saved.skynet_intel_flight_count == "10")
assert(saved.skynet_intel_system_count == tostring(count))
assert(capture("flight", {"Intelligence probe: shorter"}, read_ini, write_ini) == 1)
assert(saved.skynet_intel_flight_01 == "shorter" and saved.skynet_intel_flight_02 == "")
assert(saved.skynet_intel_flight_count == "1")
fail_key = "skynet_intel_universe_01"
local result, reason = capture("universe", {"Intelligence probe: new"}, read_ini, write_ini)
assert(not result and reason:find("verify capture chunk", 1, true))
assert(saved.skynet_intel_universe_count == "0")
fail_key = "skynet_intel_universe_01"
messages = {}
command("skynet", {"test", "intelligence", "universe"})
assert(table.concat(messages, "\n"):find("Intelligence capture failed:", 1, true))
assert(table.concat(messages, "\n"):find("nav.1 canvas visible", 1, true))
assert(writes == 0 and #sockets == 0)
fail_key = nil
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
for _, data in ipairs(handles) do
    debug.setmetatable(data[1], data[2])
    data[1]:close()
end
print("PASS: read-only intelligence probe, missing globals, bounded traversal, no native writes")
