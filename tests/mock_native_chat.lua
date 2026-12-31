-- Exercise the optional native adapter without a game or an added UI library.
local restricted = assert(dofile("tests/restricted_loader.lua"))
local commands, timers, activations, sent, messages = {}, {}, {}, {}, {}
local in_game, connected, native_calls = true, true, 0
local function native(self, key, value)
    native_calls = native_calls + 1
    return -2, nil, 42
end
local function screen()
    local row = {class = "hbox", children = {}}
    for i, name in ipairs({"Sector", "Channel", "Group", "Guild", "System"}) do
        row[i] = {class = "toggle", title = name, value = i == 2 and "ON" or "OFF",
            imcheck = "game-owned-checked", imcheckinactive = "game-owned-inactive"}
    end
    local radio = {row, class = "radio"}
    local entry = {class = "text", value = "", action = native}
    return {{ {radio} }, {false, entry}}, row, entry
end
local station, station_row, station_entry = screen()
local pda, pda_row, pda_entry = screen()
local general = {chatentry = station_entry}
local hud = {class = "text", value = "", action = native}
local function select_route(row, which)
    for i = 1, 5 do row[i].value = which == i and "ON" or "OFF" end
    for i, w in ipairs(row.children) do w.value = which == i+5 and "ON" or "OFF" end
end
local iup = {
    IGNORE = -1, DEFAULT = -2, K_CR = 13,
    GetType = function(w) assert(not w.destroyed); return w.class end,
    stationtoggle = function(attrs)
        attrs.class = "toggle"
        return attrs
    end,
    Append = function(row, w)
        assert(not w.parent and not w.destroyed)
        w.parent = row
        row.children[#row.children+1] = w
        -- Dynamic handles are intentionally not exposed in row[6].
        return row
    end,
    Map = function(w) assert(w.parent); return 0 end,
    Refresh = function(row) assert(row.class == "hbox") end,
    Detach = function(w)
        assert(w.parent and not w.destroyed)
        local children = w.parent.children
        for i, child in ipairs(children) do
            if child == w then table.remove(children, i); w.parent = nil; return end
        end
        error("not attached")
    end,
    Destroy = function(w) assert(not w.parent and not w.destroyed); w.destroyed = true end,
}
local run, env = restricted({
    StationChatArea = station, PDAChatArea = pda, GeneralChatPanel = general,
    HUD = {chatcontainer = {chatentry = hud}},
    iup = iup,
    RegisterUserCommand = function(name, fn) assert(not commands[name]); commands[name] = fn end,
    ProcessEvent = function(name, arg)
        assert(name == "ACTIVATE_CHAT_USER")
        activations[#activations+1] = arg
    end,
    Timer = function()
        local t = {}
        function t:SetTimeout(ms, fn) self.ms, self.fn, self.killed = ms, fn, false end
        function t:Kill() self.killed = true end
        timers[#timers+1] = t
        return t
    end,
})
local function latest(ms)
    for i = #timers, 1, -1 do
        if timers[i].ms == ms and not timers[i].killed then return timers[i] end
    end
    error("timer not scheduled")
end
local formatter = run("Skynet/output.lua")(function() end)
local adapter = run("Skynet/native_chat.lua")(
    function(channel, text)
        assert(channel == "public" or channel == "alliance")
        if not connected then return nil, "not connected" end
        sent[#sent+1] = {channel, text}
        return #sent
    end,
    function(message) messages[#messages+1] = message end,
    function(message) messages[#messages+1] = message end,
    function() return in_game end, formatter.chat_prompt)
assert(#timers == 0 and station_entry.action == native)
assert(commands.say_public and commands.say_alliance)
assert(not commands.skynet_public and not commands.skynet_alliance)
-- Default on, but no timer until a real in-game Resume.
in_game = false
adapter.Resume()
assert(#timers == 0)
in_game = true
adapter.Resume()
local initial_poll = latest(500)
adapter.Resume()
assert(#timers == 1 and latest(500) == initial_poll)
assert(#station_row.children == 0)
initial_poll.fn()
assert(#station_row.children == 2 and #pda_row.children == 0)
assert(station_row.children[1].title == "Public" and station_row.children[2].title == "Alliance")
assert(station_row.children[2].imcheck == station_row[1].imcheck)
assert(station_row[2].value == "ON")
local action = station_entry.action
local a, b, c = action(station_entry, 97, "normal")
assert(a == -2 and b == nil and c == 42 and native_calls == 1)
select_route(station_row, 6)
station_entry.value = "public message with spaces"
assert(action(station_entry, 13, station_entry.value) == -1)
assert(#sent == 1 and sent[1][1] == "public" and sent[1][2] == station_entry.value)
assert(station_entry.value ~= "" and native_calls == 1)
local clear = latest(120)
-- Repeated Enter before the timer should not send a duplicate.
assert(action(station_entry, 13, station_entry.value) == -1 and #sent == 1)
clear.fn()
assert(station_entry.value == "")
select_route(station_row, 7)
station_entry.value = "/skynet account set hidden hidden"
assert(action(station_entry, 13, station_entry.value) == -1 and #sent == 1 and native_calls == 1)
station_entry.value = "private draft"
connected = false
assert(action(station_entry, 13, station_entry.value) == -1 and #sent == 1)
assert(station_entry.value == "private draft" and native_calls == 1)
-- Neither native nor public may accidentally receive an alliance draft.
select_route(station_row, 2)
assert(action(station_entry, 13, station_entry.value) == -1)
select_route(station_row, 6)
connected = true
assert(action(station_entry, 13, station_entry.value) == -1 and #sent == 1)
select_route(station_row, 7)
assert(action(station_entry, 13, station_entry.value) == -1 and #sent == 2)
assert(sent[2][1] == "alliance" and sent[2][2] == "private draft")
-- User typing cancels the delayed clear; stale timer cannot erase a draft.
clear = latest(120)
assert(action(station_entry, 97, "private draft new") == -2)
station_entry.value = "private draft new"
clear.fn()
assert(station_entry.value == "private draft new")
select_route(station_row, 2)
assert(action(station_entry, 13, station_entry.value) == -1 and native_calls == 1)
-- Allow editing until the field is empty, then restore normal routing.
assert(action(station_entry, 8, "") == -2)
station_entry.value = ""
assert(action(station_entry, 97, "normal") == -2 and native_calls == 2)

-- Automatic attach when opening Navigation; no repeated widgets on return.
general.chatentry = pda_entry
latest(500).fn()
assert(#pda_row.children == 2 and pda_entry.action ~= native)
local pda_action = pda_entry.action
select_route(pda_row, 7)
pda_entry.value = "navigation alliance"
assert(pda_action(pda_entry, 13, pda_entry.value) == -1)
assert(sent[3][1] == "alliance" and sent[3][2] == "navigation alliance")
latest(120).fn()
assert(pda_entry.value == "")
select_route(pda_row, 2)
general.chatentry = station_entry
latest(500).fn()
assert(#station_row.children == 2 and station_entry.action == action)
assert(adapter.Disable())
assert(#station_row.children == 0 and #pda_row.children == 0)
assert(station_entry.action == native and pda_entry.action == native)
local timer_count = #timers
adapter.Resume()
assert(#timers == timer_count) -- manual off is respected

-- Native flight openers use the proven activation event and exact separator.
general.chatentry = hud
commands.say_public("say_public", {})
latest(120).fn()
assert(activations[1] == "\127c8a2ffPublic: ")
commands["\127c8a2ffPublic:"]("", {"several", "words"})
assert(sent[4][1] == "public" and sent[4][2] == "several words")
commands.say_alliance("", {})
latest(120).fn()
assert(activations[2] == "\12700ffffAlliance: ")
commands["\12700ffffAlliance:"]("", {"private", "words"})
assert(sent[5][1] == "alliance" and sent[5][2] == "private words")
commands["\12700ffffAlliance:"]("", {"/skynet", "account", "set", "hidden", "hidden"})
assert(#sent == 5)
-- Do not open a hidden HUD prompt when Navigation is active.
general.chatentry = pda_entry
commands.say_public("", {})
assert(#activations == 2)

-- Rebuilt UI: only new handles are touched.
assert(adapter.Enable())
latest(500).fn()
local old_action = pda_entry.action
local old_pda, old_row, old_entry = pda, pda_row, pda_entry
pda, pda_row, pda_entry = screen()
env.PDAChatArea = pda
general.chatentry = pda_entry
latest(500).fn()
assert(#pda_row.children == 2 and #old_row.children == 2)
assert(old_action(old_entry, 13, "stale") == -1 and native_calls == 2)
-- Stop with a custom radio selection: retain the guarded wrapper,
-- cancel the poll, and never route this draft to native chat.
select_route(pda_row, 7)
pda_entry.value = "not sent"
connected = false
assert(pda_entry.action(pda_entry, 13, pda_entry.value) == -1)
local old_poll = latest(500)
in_game = false
adapter.StopGame()
old_poll.fn()
assert(pda_entry.action ~= native and #pda_row.children == 2)
assert(pda_entry.action(pda_entry, 13, pda_entry.value) == -1 and #sent == 5)
select_route(pda_row, 2)
assert(pda_entry.action(pda_entry, 13, pda_entry.value) == -1)
assert(native_calls == 2)
-- Re-entering with the previous character's unsent draft cannot send it.
in_game, connected = true, true
adapter.Resume()
latest(500).fn()
select_route(pda_row, 7)
assert(pda_entry.action(pda_entry, 13, pda_entry.value) == -1 and #sent == 5)
pda_entry.value = ""
assert(pda_entry.action(pda_entry, 97, "new draft") == -2)
pda_entry.value = "new draft"
assert(pda_entry.action(pda_entry, 13, pda_entry.value) == -1 and #sent == 6)
latest(120).fn()
assert(pda_entry.value == "")

-- If another callback replaces the guarded editor, do not overwrite it
-- or leave an apparently usable Skynet destination. Protect a draft.
select_route(pda_row, 7)
pda_entry.value = "sensitive draft"
connected = false
assert(pda_entry.action(pda_entry, 13, pda_entry.value) == -1)
local replacement = function() error("replacement must not be invoked") end
pda_entry.action = replacement
latest(500).fn()
assert(pda_entry.action == replacement and pda_entry.active == "NO")
assert(pda_row.children[1].active == "NO" and pda_row.children[2].active == "NO")
assert(not adapter.Disable())
assert(pda_entry.action == replacement)
print("Native chat adapter: PASS")
