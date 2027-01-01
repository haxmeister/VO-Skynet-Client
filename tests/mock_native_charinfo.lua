-- Native K window: displayed identity, scoped local cache, native wrapper,
-- dynamic attachment, refresh/close/reopen, failures and unload.
local restricted = assert(dofile("tests/restricted_loader.lua"))
local handles, attrs, changes, timers = {}, {}, {}, {}
local invalid, calls, in_game = 0, 0, true
local function widget(class, title, ...)
    local d = {...}
    d.class, d.title, d.visible, d.dynamic, d.rastersize = class, title, "YES", {}, "100x20"
    local w = assert(io.tmpfile())
    handles[#handles+1] = {w, debug.getmetatable(w)}
    attrs[w] = d
    debug.setmetatable(w, {__index=d, __newindex=d})
    for _, c in ipairs(d) do attrs[c].parent = w end
    return w
end
local function native(w)
    calls = calls + 1
    if not attrs[w] or attrs[w].destroyed then invalid=invalid+1; error("invalid native handle") end
    return attrs[w]
end
local function change(name) changes[#changes+1] = name end
local api = {
    GetType = function(w) return native(w).class end,
    GetParent = function(w) return native(w).parent end,
    label = function(opts)
        change("label")
        local w = widget("label",opts.title)
        attrs[w].font, attrs[w].fgcolor = opts.font, opts.fgcolor
        return w
    end,
    vbox = function(opts)
        change("vbox")
        local w = widget("vbox",nil,(table.unpack or unpack)(opts))
        attrs[w].visible, attrs[w].margin, attrs[w].gap = opts.visible or "YES",opts.margin,opts.gap
        return w
    end,
    stationsubsubframebg = function(opts)
        change("native frame")
        assert(opts.bgcolor == nil and opts.image == nil and opts.border == nil and opts.font == nil)
        local w = widget("frame",nil,opts[1])
        attrs[w].bgcolor = "native"
        return w
    end,
    Append = function(p,w)
        change("append")
        local d, c = native(p),native(w)
        assert(not c.parent)
        d.dynamic[#d.dynamic+1],c.parent = w,p
        return p
    end,
    Map = function(w) assert(native(w).parent); change("map"); return 0 end,
    Refresh = function(w) assert(native(w).class == "vbox"); change("refresh") end,
    Detach = function(w)
        change("detach")
        local c = native(w)
        local p = native(c.parent)
        for i,v in ipairs(p.dynamic) do
            if v==w then table.remove(p.dynamic,i); c.parent=nil; return end
        end
        error("not appended")
    end,
    Destroy = function(w)
        change("destroy")
        assert(not native(w).parent)
        local function destroy(node)
            local d = native(node)
            for _,c in ipairs(d) do destroy(c) end
            d.destroyed=true
        end
        destroy(w)
    end
}
local function screen(title)
    local header_label = widget("label",title)
    local header = widget("vbox",nil,header_label,widget("label","Alignment"))
    local stat = widget("vbox",nil,widget("label","Statistics:"),widget("multiline","Stats"))
    local heading = widget("label","Faction Standings:")
    local factions = widget("vbox",nil,widget("hbox",nil,widget("label","Faction")))
    local column = widget("vbox",nil,heading,factions)
    local details = widget("vbox",nil,widget("hbox",nil,stat,column),widget("vbox",nil))
    local buttons1 = widget("hbox",nil,widget("button","Give Money"))
    attrs[buttons1].gap = "6"
    local close = widget("button","Close")
    local buttons2 = widget("hbox",nil,widget("button","Guild Invite"),widget("button","Buddy Invite"),
        widget("button","Duel Challenge"),widget("button","Trade"),widget("fill",nil),close)
    local main = widget("vbox",nil,header,details,widget("vbox",nil,buttons1,buttons2))
    local menu = widget("dialog",nil,widget("vbox",nil,widget("frame",nil,widget("frame",nil,main))))
    attrs[menu].visible = "NO"
    return menu,column,header_label,close,heading,factions
end
local roster = {101,102}
local player_names = {[101]="First Pilot",[102]="Other Pilot"}
local own = 99
local run, env = restricted({
    iup=api,
    GetCharacterID=function() return own end,
    GetCharacterIDByName=function(n)
        for id,name in pairs(player_names) do if name == n then return id end end
    end,
    GetPlayerName=function(id) return player_names[id] end,
    GetGuildTag=function(id) if id==101 then return "TAG" end end,
    ForEachPlayer=function(fn) for _,id in ipairs(roster) do fn(id) end end,
    GetTargetInfo=function() error("must not use live flight target") end,
})
local prefs = {state="ready",connection_id=2,character_id=3,character={show_target_standing=true}}
local scope = {state="ready",connection_id=2,character_id=3,alliance_id=4,revision=10}
local account = {state="logged_in",connection_id=2,character={id=3,vo_character_id=99}}
local entries = {[101]={standing="kos",effective_standing="protected",
    warranty_expires_at=1000,warranty_remaining_seconds=60},[102]={standing="ally",effective_standing="ally"}}
local last_id
local session = {
    GetRemoteSettings=function() return prefs end,
    GetStandings=function() return scope end,
    GetAccount=function() return account end,
    GetStanding=function(id) last_id=id; return entries[id] end
}
local function make_timer()
    local t={}
    function t:Kill() self.killed=true end
    function t:SetTimeout(ms,fn) self.ms,self.fn=ms,fn end
    timers[#timers+1]=t
    return t
end
local function tick() assert(timers[#timers].fn); timers[#timers].fn() end
local function new_adapter() return run("Skynet/native_charinfo.lua")(session,make_timer,function() return in_game end) end
local adapter = new_adapter()
assert(#changes==0 and #timers==0)
local menu,column,title,close,heading,factions = screen("Information for [TAG] First Pilot")
env.CharInfoMenu=menu
adapter.Toggle()
assert(#changes==0 and timers[#timers].ms==125)
-- A settings event arriving during the settle timer must not cancel it.
local settle=timers[#timers]
adapter.StateChanged()
assert(timers[#timers]==settle and not settle.killed)
attrs[menu].visible="YES"
tick()
local group = assert(attrs[column].dynamic[1])
local content = group[2][1]
local status,warranty=content[2],content[3]
assert(last_id==101 and status.title=="Standing: KOS" and status.fgcolor=="255 98 98")
assert(content[1].title=="SKYNET" and group[1].title==" " and content.margin=="9x9")
assert(group[2].bgcolor=="native" and warranty.title=="Warranty: 00:01:00 (Protected)")
assert(group.visible=="YES" and #attrs[column].dynamic==1)
assert(column[1]==heading and column[2]==factions and not column[3])
assert(timers[#timers].ms==1000)

entries[101].warranty_remaining_seconds=59
tick()
assert(warranty.title=="Warranty: 00:00:59 (Protected)" and #attrs[column].dynamic==1)
entries[101].warranty_remaining_seconds=0
entries[101].effective_standing="kos"
tick()
assert(warranty.title=="Warranty: Expired")
entries[101].warranty_remaining_seconds=nil
entries[101].effective_standing=nil
tick()
assert(warranty.title=="Warranty: Status unavailable")
prefs.character.show_target_standing=false
adapter.StateChanged()
assert(group.visible=="NO" and status.title=="" and warranty.title=="")
prefs.character.show_target_standing=true
adapter.StateChanged()
assert(group.visible=="YES")
scope.state="loading"
adapter.StateChanged()
assert(group.visible=="NO" and status.title=="")
scope.state="ready"
adapter.StateChanged()
assert(group.visible=="YES")
own=199
adapter.StateChanged()
assert(group.visible=="NO" and status.title=="")
own=99

-- An open dialog can change header without a flight TARGET_CHANGED.
attrs[title].title="Information for Other Pilot"
tick()
assert(last_id==102 and status.title=="Standing: Ally" and warranty.title=="Warranty: None")
entries[102]=nil
adapter.StateChanged()
assert(status.title=="Standing: Unknown" and warranty.title=="Warranty: None")
entries[102]={standing="ally",effective_standing="ally"}
roster={}
tick()
assert(group.visible=="NO" and status.title=="")
roster={101,102}
tick()
assert(group.visible=="YES")
attrs[title].title="Information for [WRONG] First Pilot"
tick()
assert(group.visible=="NO")
attrs[title].title="Information for *NPC"
tick()
assert(group.visible=="NO")

-- Closing with no event stops the one-shot poll; next open clears
-- the old group before settling and reuses it without duplication.
attrs[title].title="Information for Other Pilot"
tick()
assert(group.visible=="YES")
attrs[menu].visible="NO"
local old=timers[#timers]
local n=#timers
tick()
assert(#timers==n)
attrs[menu].visible="YES"
attrs[title].title="Information for [TAG] First Pilot"
adapter.Toggle()
assert(group.visible=="NO" and status.title=="")
tick()
assert(group.visible=="YES" and last_id==101 and #attrs[column].dynamic==1)
old.fn()
assert(#attrs[column].dynamic==1)
-- If the dialog changes outside the verified full layout, current
-- right-column anchors are enough to clear only our own group.
attrs[close].title="Different"
tick()
assert(group.visible=="NO" and status.title=="")
attrs[close].title="Close"
adapter.Toggle()
tick()
assert(group.visible=="YES")
adapter.Reset()
assert(group.visible=="NO" and status.title=="")
adapter.Toggle()
tick()
local pending=timers[#timers]
in_game=false
attrs[menu].destroyed=true
local before=calls
adapter.Stop()
pending.fn()
adapter.Toggle()
adapter.StateChanged()
assert(calls==before and invalid==0)

-- Append/map failure cleans only the owned subtree and reserves the
-- panel rather than repeatedly allocating or dereferencing dead handles.
in_game=true
adapter=new_adapter()
menu,column=screen("Information for Other Pilot")
env.CharInfoMenu=menu
attrs[menu].visible="YES"
local original_map=api.Map
api.Map=function() return 1 end
adapter.Toggle()
tick()
assert(#attrs[column].dynamic==0)
local prior=#changes
tick()
assert(#changes==prior and invalid==0)
api.Map=original_map
adapter.Stop()

-- Missing styled wrapper is an optional capability, not a failure
-- that creates partial generic controls or timers.
adapter=new_adapter()
local wrapper=api.stationsubsubframebg
api.stationsubsubframebg=nil
local previous=#timers
adapter.Toggle()
assert(#timers==previous)
api.stationsubsubframebg=wrapper
adapter.Stop()
for _,saved in ipairs(handles) do
    debug.setmetatable(saved[1],saved[2])
    saved[1]:close()
end
print("Native K character info: identity, cache scope, countdown, native style, reuse and teardown: PASS")
