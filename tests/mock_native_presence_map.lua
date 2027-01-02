-- The native map is a Lua userdata tree, just as in VO. Keep the
-- adapter in the same strict sandbox as the running plugin.
local restricted = dofile("tests/restricted_loader.lua")
local fields, handles, writes, timers, warnings = {}, {}, {}, {}, {}
local cache, reads, playing = {state = "not_logged_in"}, 0, true
local cyan = "0 255 255"
local active_map
local function widget(kind, child)
    local handle = assert(io.tmpfile())
    handles[#handles+1] = {handle, debug.getmetatable(handle)}
    local data = {kind = kind, visible = "YES", [1] = child}
    fields[handle] = data
    if child then fields[child].parent = handle end
    debug.setmetatable(handle, {
        __index = function(_, key)
            if kind == "navmap" then
                assert(handle == active_map, "stale native map read")
                if key:match("^color%d+$") then key = key:upper() end
            end
            return data[key]
        end,
        __newindex = function(_, key, value)
            assert(handle == active_map and kind == "navmap", "stale or unrelated native handle write")
            assert(key:match("^COLOR%d+$") and (value == cyan or value == nil))
            writes[#writes+1] = {handle, key, value}
            data[key] = value
        end,
    })
    return handle
end
local run, env = restricted({
    iup = {
        GetType = function(w) return fields[w].kind end,
        GetParent = function(w) return fields[w].parent end,
    },
})
local function build()
    local map = widget("navmap")
    local root = widget("hbox", widget("frame", widget("hbox", widget("zbox", map))))
    return root, map
end
local function show(root, map)
    env.PDAShipNavigationTab, active_map = root, map
end
local function ready(rows, alliance)
    cache = {state = "ready", connection_id = 1, character_id = 9,
        alliance_id = alliance or 5, characters = rows}
end
local function pilot(id, sector) return {id=id, sector=sector} end
local function timer()
    local t = {}
    function t:SetTimeout(ms, callback)
        assert(ms == 500)
        self.callback = callback
    end
    function t:Kill() self.killed = true end
    timers[#timers+1] = t
    return t
end
local function tick()
    local t = assert(timers[#timers])
    assert(not t.killed and t.callback)
    local n = reads
    t.callback()
    assert(reads == n, "display timer must not read the session")
end
local adapter = run("Skynet/native_presence_map.lua")({
    GetPresence = function() reads = reads+1; return cache end,
}, run("Skynet/native_navmap.lua"), timer, function() return playing end,
    function(msg) warnings[#warnings+1] = msg end)
local root, map = build()
show(root, map)
local color = fields[map]
local function count(n) assert(#writes == n, "unexpected number of writes: " .. #writes) end
ready({pilot(9, 4764), pilot(10, 4765), pilot(11, 4765), pilot(12, 4766),
    pilot(13, 4767), pilot(14, nil), pilot(15, 9000), pilot(16, 4768), pilot(17, 4769)})
color.COLOR4766, color.COLOR4768 = "1 2 3", cyan -- pre-existing colors
adapter.StateChanged()
assert(reads == 0 and #timers == 0)
count(0)
color.visible = "NO"
assert(adapter.Enable())
assert(adapter.Status():find("waiting for visible map", 1, true))
count(0)
assert(#timers == 1)
color.visible = "YES"
tick()
count(3)
assert(color.COLOR4764 == nil and color.COLOR4765 == cyan and color.COLOR4767 == cyan
    and color.COLOR4769 == cyan and color.COLOR4766 == "1 2 3" and color.COLOR4768 == cyan)
assert(color.COLOR9000 == nil)
assert(adapter.Status():find("3 marked, 5 live alliance sectors", 1, true))
tick()
count(3)
-- One of two members moves; retain their old sector until both leave.
ready({pilot(9,4764), pilot(10,4770), pilot(11,4765), pilot(12,4766),
    pilot(13,4767), pilot(16,4768), pilot(17,4769)})
adapter.StateChanged()
count(4)
assert(color.COLOR4770 == cyan and color.COLOR4765 == cyan)
ready({pilot(9,4764), pilot(10,4770), pilot(12,4766), pilot(13,4767),
    pilot(16,4768), pilot(17,4769)})
adapter.StateChanged()
count(5)
assert(color.COLOR4765 == nil and color.COLOR4770 == cyan)
-- A view reset clears a color; restore only our value. External values
-- take over a previously marked sector and are not touched.
color.COLOR4770, color.COLOR4767 = nil, "5 6 7"
tick()
count(6)
assert(color.COLOR4770 == cyan and color.COLOR4767 == "5 6 7")
-- Permission revocation while the map is hidden must clear our colors.
color.visible = "NO"
cache = {state = "paused"}
adapter.StateChanged()
count(8)
assert(color.COLOR4770 == nil and color.COLOR4769 == nil and color.COLOR4767 == "5 6 7"
    and color.COLOR4766 == "1 2 3" and color.COLOR4768 == cyan)
assert(timers[#timers].killed and adapter.Status():find("roster: paused", 1, true))
local stale_timer = timers[#timers]
stale_timer.callback()
count(8)
-- A rebuilt map is resolved afresh; never access the old userdata
-- until the full native tree verifies that it is current again.
color.visible = "YES"
ready({pilot(9,4764), pilot(10,4771)})
adapter.StateChanged()
count(9)
local r2, m2 = build()
show(r2, m2)
tick()
count(10)
assert(fields[m2].COLOR4771 == cyan)
ready({pilot(10,4772)}, 6)
adapter.StateChanged()
count(12)
assert(fields[m2].COLOR4771 == nil and fields[m2].COLOR4772 == cyan)
show(root, map)
tick()
count(14)
assert(color.COLOR4771 == nil and color.COLOR4772 == cyan)
-- Disabling removes markers even on a hidden map. Previously rebuilt
-- maps are cleaned when seen again, without writing to stale handles.
color.visible = "NO"
assert(adapter.Disable())
count(15)
show(r2, m2)
tick()
count(16)
assert(fields[m2].COLOR4772 == nil and timers[#timers].callback)
assert(adapter.Status():find("0 marked, 0 live alliance sectors", 1, true))
-- A timer callback can finish cleanup without scheduling another timer.
local n = #timers
stale_timer.callback()
assert(#timers == n)
count(16)
assert(adapter.Enable())
count(17)
adapter.StopGame()
count(18)
assert(fields[m2].COLOR4772 == nil and timers[#timers].killed)
playing = false
assert(not adapter.Enable())
assert(#warnings == 0)
for _, entry in ipairs(handles) do
    debug.setmetatable(entry[1], entry[2])
    entry[1]:close()
end
print("Native alliance map: opt-in, live markers, moves, external colors, invalidation, rebuilt map and cleanup: PASS")
