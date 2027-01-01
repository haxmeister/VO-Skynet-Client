-- Exercise the optional HUD adapter using real userdata and dynamic IUP
-- children which do not appear in the original Lua numeric child list.
local restricted = assert(dofile("tests/restricted_loader.lua"))
local handles, attrs, changes = {}, {}, {}
local invalid, in_game = 0, true

local function widget(kind, title, ...)
    local d = {...}
    d.class, d.title, d.visible, d.dynamic = kind, title, "YES", {}
    local w = assert(io.tmpfile())
    handles[#handles + 1] = {w, debug.getmetatable(w)}
    attrs[w] = d
    debug.setmetatable(w, {__index = d, __newindex = d})
    for _, child in ipairs(d) do attrs[child].parent = w end
    return w
end
local function native(w)
    if type(w) ~= "userdata" or not attrs[w] or attrs[w].destroyed then
        invalid = invalid + 1
        error("invalid native handle")
    end
    return attrs[w]
end
local function changed(name) changes[#changes + 1] = name end
local function screen(font)
    local name, ship = widget("label", "Player"), widget("label", "Ship")
    attrs[name].font, attrs[ship].font = font, font
    local health, distance, nation, ping = widget("progressbar", "Health"),
        widget("label", "100m"), widget("label", "Nation"), widget("label", "Ping")
    local rows = {
        widget("hbox", nil, widget("label", "Name:"), name),
        widget("hbox", nil, widget("label", "Health:"), widget("zbox", nil, health)),
        widget("hbox", nil, widget("label", "Distance:"), distance, ping),
        widget("hbox", nil, widget("label", "Nation:"), nation),
        widget("hbox", nil, widget("label", "Ship:"), ship),
    }
    local panel = widget("vbox", nil, (table.unpack or unpack)(rows))
    local frame = widget("frame", nil, panel)
    attrs[frame].rastersize = "256x88"
    return {targetname = name, targetshiptype = ship, targethealth = health,
        targetdistance = distance, targetnation = nation, targetpingstatus = ping},
        panel, rows, frame
end

local iup = {
    GetType = function(w) return native(w).class end,
    GetParent = function(w) return native(w).parent end,
    label = function(opts)
        changed("label")
        local w = widget("label", opts.title)
        attrs[w].font, attrs[w].fgcolor, attrs[w].expand = opts.font, opts.fgcolor, opts.expand
        return w
    end,
    Append = function(p, w)
        changed("append")
        local d, c = native(p), native(w)
        assert(not c.parent)
        d.dynamic[#d.dynamic+1], c.parent = w, p
        return p
    end,
    Map = function(w) assert(native(w).parent); changed("map"); return 0 end,
    Refresh = function(p) assert(native(p).class == "vbox"); changed("refresh") end,
    Detach = function(w)
        changed("detach")
        local c = native(w)
        local d = native(c.parent)
        for i, child in ipairs(d.dynamic) do
            if child == w then table.remove(d.dynamic, i); c.parent = nil; return end
        end
        error("not attached")
    end,
    Destroy = function(w)
        changed("destroy")
        assert(not native(w).parent)
        attrs[w].destroyed = true
    end,
}
local run, env = restricted({iup = iup})
local hud = run("Skynet/native_target.lua")(function() return in_game end)
assert(#changes == 0 and not hud.Show("ALLY", "ally"))
local native_hud, panel, rows, frame = screen("15.542857142857")
env.HUD = native_hud
in_game = false
assert(not hud.Show("ALLY", "ally") and #changes == 0)
in_game = true
assert(hud.Show("ALLY", "ally"))
local label = attrs[panel].dynamic[1]
assert(label and panel[6] == nil and label.font == native_hud.targetshiptype.font)
assert(label.title == "Skynet: ALLY" and label.visible == "YES")
assert(label.fgcolor == "116 222 134")
assert(attrs[frame].rastersize == "256x88")
local n = #changes
assert(hud.Show("ALLY", "ally") and #changes == n)
hud.Hide()
assert(label.title == "" and label.visible == "NO" and #attrs[panel].dynamic == 1)
assert(hud.Show("Warranty 00:01:00", "protected"))
assert(label.title == "Skynet: Warranty 00:01:00" and label.visible == "YES")
assert(label.fgcolor == "255 180 85")
native_hud.targetshiptype.font = "18.731707317073"
assert(hud.Show("KOS", "kos") and label.font == "18.731707317073")
for i = 1, 5 do assert(panel[i] == rows[i]) end

-- Rebuild: replace all native handles; no read of the old handles.
local old_label = label
native_hud, panel, rows, frame = screen("12.5")
attrs[old_label].destroyed = true
env.HUD = native_hud
assert(hud.Show("NEUTRAL", "neutral"))
label = attrs[panel].dynamic[1]
assert(label and label ~= old_label and label.font == "12.5")
hud.Stop()
assert(#attrs[panel].dynamic == 0 and attrs[label].destroyed)
for i = 1, 5 do assert(panel[i] == rows[i]) end

-- A temporarily hidden/replaced HUD can return without adding a
-- second dynamic label. Hide before changing contexts, as on target change.
native_hud, panel = screen("15.5")
env.HUD = native_hud
assert(hud.Show("ALLY", "ally"))
local first_hud, first_panel, first_label = native_hud, panel, attrs[panel].dynamic[1]
hud.Hide()
native_hud, panel = screen("18.7")
env.HUD = native_hud
assert(hud.Show("KOS", "kos"))
hud.Hide()
env.HUD = first_hud
assert(hud.Show("NEUTRAL", "neutral"))
assert(#attrs[first_panel].dynamic == 1 and attrs[first_panel].dynamic[1] == first_label)
hud.Stop()
env.HUD = native_hud
hud.Stop()

-- Unsupported layout or font does not create a label.
native_hud, panel = screen(nil)
env.HUD = native_hud
n = #changes
assert(not hud.Show("ALLY", "ally") and #changes == n)
native_hud, panel = screen("15.5")
env.HUD = native_hud
attrs[panel][6] = widget("label", "Other plugin")
assert(not hud.Show("ALLY", "ally") and #changes == n)

-- Mapping failure rolls back the empty plugin-owned label.
native_hud, panel = screen("15.5")
env.HUD = native_hud
local map = iup.Map
iup.Map = function(w) assert(native(w).parent); changed("map-fail"); return false end
assert(not hud.Show("ALLY", "ally") and #attrs[panel].dynamic == 0)
iup.Map = map
assert(hud.Show("ALLY", "ally"))
label = attrs[panel].dynamic[1]
hud.Stop()
assert(attrs[label].destroyed and invalid == 0)

for _, saved in ipairs(handles) do
    debug.setmetatable(saved[1], saved[2])
    saved[1]:close()
end
print("Native target HUD: ownership, font, hide/show, rebuild, failures and teardown: PASS")

-- Test the target controller independently of a native game or server.
local run = restricted({})
local new_notice = run("Skynet/target_notice.lua")
local timers, reports, shown = {}, {}, {}
local settings = {state = "ready", connection_id = 1, character_id = 2,
    character = {show_target_standing = true}}
local scope = {state = "ready", connection_id = 1, character_id = 2, alliance_id = 3}
local entry = {effective_standing = "ally"}
local current_name, current_id = "Pilot", 10
local available, timer_fail, stopped = true, false, false
local displayed
local session = {
    GetRemoteSettings = function() return settings end,
    GetStandings = function() return scope end,
    GetStanding = function(id) assert(id == current_id); return entry end,
}
local function make_timer()
    if timer_fail then return nil end
    local t = {}
    function t:SetTimeout(ms, fn) self.ms, self.fn = ms, fn end
    function t:Kill() self.killed = true end
    timers[#timers + 1] = t
    return t
end
local surface = {
    Show = function(text, standing)
        if not available then return false end
        displayed = {text, standing}
        shown[#shown + 1] = displayed
        return true
    end,
    Hide = function() displayed = nil end,
    Stop = function() stopped = true end,
}
local notice = new_notice(session, function() return current_name, current_id end,
    function(name, id, message) reports[#reports+1] = {name, id, message} end, make_timer, surface)
local function fire(ms)
    local t = timers[#timers]
    assert(t.ms == ms and not t.killed)
    t.fn()
    return t
end
notice.TargetChanged()
assert(not displayed)
fire(125)
assert(displayed[1] == "ALLY" and #reports == 0)
entry = {effective_standing = "protected", warranty_remaining_seconds = 60, warranty_expires_at = 100}
notice.StateChanged()
assert(displayed[1] == "Warranty 00:01:00")
entry.warranty_remaining_seconds = 59
fire(1000)
assert(displayed[1] == "Warranty 00:00:59")
entry = {effective_standing = "kos", standing = "kos", warranty_remaining_seconds = 0}
fire(1000)
assert(displayed[1] == "KOS" and #reports == 0)
entry = {effective_standing = "protected", warranty_remaining_seconds = 1, warranty_expires_at = 200}
notice.StateChanged()
local stale = timers[#timers]
scope.state = "loading"
notice.StateChanged()
assert(not displayed and stale.killed)
stale.fn()
assert(not displayed)
scope.state = "ready"
entry = {effective_standing = "ally"}
notice.StateChanged()
assert(displayed[1] == "ALLY")
-- Target changes hide immediately, including unknown/nonplayer targets.
current_name, current_id, entry = nil, nil, nil
notice.TargetChanged()
assert(not displayed)
fire(125)
fire(175)
assert(not displayed and #reports == 0)
current_name, current_id, entry = "Pilot", 10, {effective_standing = "kos"}
available = false
notice.TargetChanged()
fire(125)
assert(not displayed and reports[#reports][3] == "KOS")
local count = #reports
notice.TargetChanged()
fire(125)
assert(#reports == count)
available = true
notice.TargetChanged()
fire(125)
assert(displayed[1] == "KOS" and #reports == count)
settings.character.show_target_standing = false
notice.StateChanged()
assert(not displayed)
settings.character.show_target_standing = true
notice.StateChanged()
fire(125)
assert(displayed[1] == "KOS")
-- If a new target arrives during a cache refresh, wait for the same
-- target-settling delay when the cache becomes ready.
scope.state = "loading"
notice.StateChanged()
assert(not displayed)
current_name, current_id = "New Pilot", 11
entry = {effective_standing = "ally"}
notice.TargetChanged()
scope.state = "ready"
notice.StateChanged()
assert(not displayed)
fire(125)
assert(displayed[1] == "ALLY")

-- A failed warranty timer may not leave an outdated protected display.
entry = {effective_standing = "protected", warranty_remaining_seconds = 5, warranty_expires_at = 300}
timer_fail = true
notice.StateChanged()
assert(not displayed and reports[#reports][3] == "PROTECTED (~5s remaining)")
notice.Stop()
assert(stopped and not displayed)
print("Target HUD controller: cache scope, local countdown, cancellation, preference and chat fallback: PASS")
