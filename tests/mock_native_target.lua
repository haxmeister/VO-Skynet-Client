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
    vbox = function(opts)
        changed("vbox")
        return widget("vbox", nil, (table.unpack or unpack)(opts))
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
        local function destroy_tree(d)
            for _, child in ipairs(d) do destroy_tree(native(child)) end
            d.destroyed = true
        end
        destroy_tree(native(w))
    end,
}
local run, env = restricted({iup = iup})
local hud = run("Skynet/native_target.lua")(function() return in_game end)
assert(#changes == 0 and not hud.Show("ally"))
local native_hud, panel, rows, frame = screen("15.542857142857")
env.HUD = native_hud
in_game = false
assert(not hud.Show("ally") and #changes == 0)
in_game = true
assert(hud.Show("ally"))
local group = assert(attrs[panel].dynamic[1])
local spacer, heading, status, warranty = group[1], group[2], group[3], group[4]
assert(panel[6] == nil and native(group).class == "vbox")
assert(spacer.title == " " and heading.title == "SKYNET" and heading.fgcolor == "255 180 85")
for i = 1, 4 do assert(group[i].font == native_hud.targetshiptype.font and native(group[i]).parent == group) end
assert(status.title == "Standing: Ally" and group.visible == "YES")
assert(status.fgcolor == "116 222 134")
assert(warranty.title == "" and warranty.visible == "NO")
assert(attrs[frame].rastersize == "256x88")
local n = #changes
assert(hud.Show("ally") and #changes == n)
hud.Hide()
assert(status.title == "" and warranty.title == "" and group.visible == "NO" and #attrs[panel].dynamic == 1)
assert(hud.Show("protected", "00:01:00"))
assert(status.title == "Standing: Protected" and group.visible == "YES")
assert(status.fgcolor == "255 180 85")
assert(warranty.title == "Warranty: 00:01:00" and warranty.visible == "YES")
n = #changes
assert(hud.Show("protected", "00:00:59"))
assert(warranty.title == "Warranty: 00:00:59" and #changes == n + 1)
assert(attrs[panel].dynamic[1] == group)
native_hud.targetshiptype.font = "18.731707317073"
assert(hud.Show("kos") and status.title == "Standing: KOS")
for i = 1, 4 do assert(group[i].font == "18.731707317073") end
assert(warranty.title == "" and warranty.visible == "NO")
assert(heading.fgcolor == "255 180 85" and status.fgcolor == "255 98 98")
for i = 1, 5 do assert(panel[i] == rows[i]) end

-- Rebuild: replace all native handles; no read of the old handles.
local old_group = group
native_hud, panel, rows, frame = screen("12.5")
attrs[old_group].destroyed = true
env.HUD = native_hud
assert(hud.Show("neutral"))
group = attrs[panel].dynamic[1]
assert(group and group ~= old_group and group[3].font == "12.5")
hud.Stop()
assert(#attrs[panel].dynamic == 0 and attrs[group].destroyed)
for i = 1, 4 do assert(attrs[group[i]].destroyed) end
for i = 1, 5 do assert(panel[i] == rows[i]) end

-- A temporarily hidden/replaced HUD can return without adding a
-- second dynamic label. Hide before changing contexts, as on target change.
native_hud, panel = screen("15.5")
env.HUD = native_hud
assert(hud.Show("ally"))
local first_hud, first_panel, first_label = native_hud, panel, attrs[panel].dynamic[1]
hud.Hide()
native_hud, panel = screen("18.7")
env.HUD = native_hud
assert(hud.Show("kos"))
hud.Hide()
env.HUD = first_hud
assert(hud.Show("neutral"))
assert(#attrs[first_panel].dynamic == 1 and attrs[first_panel].dynamic[1] == first_label)
hud.Stop()
env.HUD = native_hud
hud.Stop()

-- Unsupported layout or font does not create a label.
native_hud, panel = screen(nil)
env.HUD = native_hud
n = #changes
assert(not hud.Show("ally") and #changes == n)
native_hud, panel = screen("15.5")
env.HUD = native_hud
attrs[panel][6] = widget("label", "Other plugin")
assert(not hud.Show("ally") and #changes == n)

-- Mapping failure rolls back the empty plugin-owned label.
native_hud, panel = screen("15.5")
env.HUD = native_hud
local map = iup.Map
iup.Map = function(w) assert(native(w).parent); changed("map-fail"); return false end
assert(not hud.Show("ally") and #attrs[panel].dynamic == 0)
iup.Map = map
assert(hud.Show("ally"))
group = attrs[panel].dynamic[1]
hud.Stop()
assert(attrs[group].destroyed and invalid == 0)

-- Missing vbox constructor must select the chat fallback without edits.
native_hud, panel = screen("15.5")
env.HUD = native_hud
local vbox = iup.vbox
iup.vbox = nil
n = #changes
assert(not hud.Show("ally") and #changes == n)
iup.vbox = vbox

-- Failed ownership verification during off-HUD construction never appends.
iup.vbox = function() return widget("vbox", nil) end
assert(not hud.Show("ally") and #attrs[panel].dynamic == 0)
n = #changes
assert(not hud.Show("ally") and #changes == n, "do not retry uncertain construction")
iup.vbox = vbox
native_hud, panel = screen("15.5")
env.HUD = native_hud

-- Invalid protected text must clear the entire previous display.
assert(hud.Show("protected", "00:00:10"))
group = attrs[panel].dynamic[1]
assert(not hud.Show("protected"))
assert(group.visible == "NO" and group[3].title == "" and group[4].title == "")
hud.Stop()
assert(attrs[group].destroyed and invalid == 0)

-- VO's native UNLOAD_INTERFACE handler may run before Skynet's:
-- HUD globals still refer to deleted userdata. Stop, its preceding
-- Reset/Hide, and later disconnect/account callbacks must make no
-- native reads or writes once the lifecycle's in_game guard is false.
native_hud, panel, rows, frame = screen("16.2")
env.HUD = native_hud
assert(hud.Show("protected", "00:00:10"))
group = attrs[panel].dynamic[1]
local function mark_dead(w)
    local data = native(w)
    for _, child in ipairs(data) do mark_dead(child) end
    for _, child in ipairs(data.dynamic) do mark_dead(child) end
    data.destroyed = true
end
mark_dead(frame)
in_game = false
n = #changes
hud.Hide()
hud.Stop()
hud.Hide() -- session.Stop emits disconnect/account reset notifications
assert(not hud.Show("ally"))
assert(#changes == n and invalid == 0, "must not touch dead HUD handles on unload")
-- A fresh game HUD after leaving the game can still create its own group.
native_hud, panel = screen("17.5")
env.HUD = native_hud
in_game = true
assert(hud.Show("ally"))
hud.Stop()
assert(invalid == 0)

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
    Show = function(standing, warranty)
        if not available then return false end
        displayed = {standing, warranty}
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
assert(displayed[1] == "ally" and #reports == 0)
entry = {effective_standing = "protected", warranty_remaining_seconds = 60, warranty_expires_at = 100}
notice.StateChanged()
assert(displayed[1] == "protected" and displayed[2] == "00:01:00")
entry.warranty_remaining_seconds = 59
fire(1000)
assert(displayed[1] == "protected" and displayed[2] == "00:00:59")
entry = {effective_standing = "kos", standing = "kos", warranty_remaining_seconds = 0}
fire(1000)
assert(displayed[1] == "kos" and #reports == 0)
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
assert(displayed[1] == "ally")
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
assert(displayed[1] == "kos" and #reports == count)
settings.character.show_target_standing = false
notice.StateChanged()
assert(not displayed)
settings.character.show_target_standing = true
notice.StateChanged()
fire(125)
assert(displayed[1] == "kos")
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
assert(displayed[1] == "ally")

-- A failed warranty timer may not leave an outdated protected display.
entry = {effective_standing = "protected", warranty_remaining_seconds = 5, warranty_expires_at = 300}
timer_fail = true
notice.StateChanged()
assert(not displayed and reports[#reports][3] == "PROTECTED (~5s remaining)")
notice.Stop()
assert(stopped and not displayed)
print("Target HUD controller: cache scope, local countdown, cancellation, preference and chat fallback: PASS")
