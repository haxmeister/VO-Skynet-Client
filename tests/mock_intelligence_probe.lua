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

-- Explicit one-sector color test. The simulator allows only the
-- known COLOR key; ordinary map attributes remain read-only.
local paints, test_timers, paint_mode, actual_color = {}, {}, "readable", nil
local map_fields = attrs[native_map]
debug.setmetatable(native_map, {
    __index = function(_, key)
        if key == "COLOR4713" or key == "color4713" then
            if paint_mode == "writeonly" then return nil end
            return actual_color
        end
        return map_fields[key]
    end,
    __newindex = function(_, key, value)
        assert(key == "COLOR4713" and (value == "255 0 255" or value == nil))
        paints[#paints+1] = value or "nil"
        actual_color = value
    end,
})
local timer_failure = false
env.Timer = function()
    local timer = {}
    function timer:SetTimeout(ms, fn)
        assert(ms == 30000)
        if timer_failure then return false end
        self.callback = fn
    end
    function timer:Kill() self.killed = true end
    test_timers[#test_timers+1] = timer
    return timer
end
local function color_command(action, sector_id)
    messages = {}
    commands.skynet("skynet", {"test", "navmap", action, sector_id})
    return table.concat(messages, "\n")
end
assert(color_command("color"):find("readback confirmed", 1, true))
assert(actual_color == "255 0 255" and #paints == 1)
assert(color_command("color"):find("Clear the active test", 1, true))
assert(#paints == 1)
local first_timer = test_timers[#test_timers]
assert(color_command("clear"):find("Test color cleared", 1, true))
assert(actual_color == nil and #paints == 2 and first_timer.killed)
first_timer.callback()
assert(#paints == 2) -- stale callback cannot change a new color

-- No overwriting an existing readable color.
actual_color = "20 40 60"
assert(color_command("color"):find("already has a color", 1, true))
assert(actual_color == "20 40 60" and #paints == 2)
actual_color = nil
timer_failure = true
assert(color_command("color"):find("Could not arm", 1, true))
assert(actual_color == nil and #paints == 2)
timer_failure = false

-- No getter after a write: visual proof is needed, but the timer
-- still attempts to restore the initial nil state.
paint_mode = "writeonly"
assert(color_command("color"):find("readback nil; check map", 1, true))
assert(actual_color == "255 0 255" and #paints == 3)
test_timers[#test_timers].callback()
assert(actual_color == nil and #paints == 4)
paint_mode = "readable"

-- Don't clear a color another plugin installed during our test.
assert(color_command("color"):find("readback confirmed", 1, true))
actual_color = "1 2 3"
test_timers[#test_timers].callback()
assert(actual_color == "1 2 3" and #paints == 5)
actual_color = nil

-- Revalidate the native chain on timeout. If the game rebuilt its
-- map, do not dereference or restore the discarded handle.
assert(color_command("color"):find("readback confirmed", 1, true))
env.PDAShipNavigationTab = nil
test_timers[#test_timers].callback()
assert(#paints == 6)
env.PDAShipNavigationTab = nav_root
actual_color = nil

-- The universe may use small item IDs: refuse the ambiguous range.
map_fields.CLICKEDID = 19
assert(color_command("color"):find("Select a sector", 1, true))
assert(#paints == 6)
-- An explicit sector ID must override the stale map-click ID.
assert(color_command("color", "4713"):find("COLOR4713 (explicit ID)", 1, true))
assert(actual_color == "255 0 255" and #paints == 7)
assert(color_command("clear"):find("Test color cleared", 1, true))
assert(actual_color == nil and #paints == 8)
assert(color_command("color", "8449"):find("Use a sector ID", 1, true))
assert(color_command("color", "invalid"):find("Use a sector ID", 1, true))
assert(color_command("clear", "4713"):find("Usage:", 1, true))
assert(#paints == 8)
map_fields.CLICKEDID = 4713
-- Read only the shape of a selected native note and recognized colors.
env.SystemNotes = {[19] = {name="Private system", [4713]={note="Private note", color="12 34 56"},
    colors={[4713]="1 2 3", [4714]="4 5 6"}, [4714]="Private other sector"}}
messages = {}
commands.skynet("skynet", {"test", "navmap", "notes", "4713"})
output = table.concat(messages, "\n")
assert(output:find("SystemNotes[19][4713] fields: color=12 34 56, note=string (12 bytes)",1,true))
assert(output:find("SystemNotes[19].colors[4713]: 1 2 3",1,true))
assert(not output:find("Private",1,true) and not output:find("4 5 6",1,true))
assert(output:find("ship PDA COLOR4713: nil",1,true))
assert(env.SystemNotes[19][4713].note == "Private note" and #paints == 8 and writes == 0 and #sockets == 0)
assert(color_command("notes", "invalid"):find("Use a sector ID",1,true))
assert(writes == 0 and #sockets == 0)
-- A live native color is copied into an empty shared entry, without
-- note text, native-widget writes, storage calls or network requests.
local colors = env.SystemNotes[19].colors
colors[4713] = 127
env.SaveSystemNotes = function() error("unexpected save") end
env.LoadSystemNotes = function() error("unexpected load") end
local function shared(action, target, source)
    messages = {}
    commands.skynet("skynet", {"test", "navmap", action, target, source})
    return table.concat(messages, "\n")
end
assert(shared("sharedcolor", "4715", "bad"):find("target=4715, source=invalid string", 1, true))
assert(shared("sharedcolor", "4714", "4713"):find("Target already has", 1, true))
assert(shared("sharedcolor", "5000", "4713"):find("same system", 1, true))
assert(shared("sharedcolor", "4715", "4716"):find("existing native numeric color", 1, true))
timer_failure = true
assert(shared("sharedcolor", "4715", "4713"):find("Could not arm", 1, true))
assert(colors[4715] == nil)
timer_failure = false
-- Simulate a protected-call wrapper that only forwards three
-- arguments; the command must capture both IDs instead.
local old_pcall = env.pcall
env.pcall = function(fn, a, b, c) return pcall(fn, a, b, c) end
assert(shared("sharedcolor", "4715", "4713 "):find("colors[4715]=127", 1, true))
env.pcall = old_pcall
assert(colors[4715] == 127 and env.SystemNotes[19][4715] == nil and colors[4713] == 127)
assert(shared("sharedcolor", "4716", "4713"):find("Clear the active test color", 1, true))
local shared_timer = test_timers[#test_timers]
assert(shared("sharedclear"):find("Shared test color cleared", 1, true))
assert(shared_timer.killed and colors[4715] == nil)
assert(shared("sharedcolor", "4715", "4713"):find("colors[4715]=127", 1, true))
shared_timer.callback()
assert(colors[4715] == 127)
test_timers[#test_timers].callback()
assert(colors[4715] == nil)
assert(shared("sharedcolor", "4715", "4713"):find("colors[4715]=127", 1, true))
colors[4715] = 42
assert(shared("sharedclear"):find("left unchanged", 1, true))
assert(colors[4715] == 42)
colors[4715] = nil
assert(#paints == 8 and writes == 0 and #sockets == 0)
-- Incorrect native parent rejects the map before any attribute call.
api.GetAttributes = function() attribute_calls = attribute_calls+1 end
attrs[native_map].parent = nil
messages = {}
commands.skynet("skynet", {"test", "navmap"})
assert(table.concat(messages, "\n"):find("Layout differs", 1, true))
assert(attribute_calls == 1 and writes == 0 and #sockets == 0)
-- Interface teardown also clears a pending shared-model test.
assert(shared("sharedcolor", "4715", "4713"):find("colors[4715]=127", 1, true))
handlers.UNLOAD_INTERFACE:UNLOAD_INTERFACE()
assert(colors[4715] == nil and test_timers[#test_timers].killed)
for _, data in ipairs(handles) do
    debug.setmetatable(data[1], data[2])
    data[1]:close()
end
print("PASS: read-only intelligence probe, missing globals, bounded traversal, no native writes")
