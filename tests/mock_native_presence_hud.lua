local restricted=dofile("tests/restricted_loader.lua")
local ui=dofile("tests/mock_presence_hud_ui.lua")()
local run,env=restricted({iup=ui.api,
    FactionColor_RGB={[1]="255 0 0",[3]="0 200 100",[8]="44 55 66"},
    rgbtohex=function(rgb)
        if rgb == "255 0 0" then return "\127FF0000" end
        if rgb == "0 200 100" then return "\12700C864" end
        if rgb == "44 55 66" then return "\1272C3742" end
    end})
local appearance=run("Skynet/appearance.lua")
local output=run("Skynet/output.lua")(function() end)
local in_game, reads=true,0
local cache={state="not_logged_in"}
local hud,anchor=ui.hud()
env.HUD=hud
local new_panel=run("Skynet/native_presence_hud.lua")
local adapter=new_panel({
    GetPresence=function() reads=reads+1; return cache end
},function() return in_game end, output.character_label, function(row)
    local info=appearance.GetFaction(row.faction_id) or {}
    info.guild_tag=row.guild_tag
    return info
end, appearance.GetFaction)
local function raw(visible) return ui.titles(anchor,visible) end
local function plain(value) return (value:gsub("\127%x%x%x%x%x%x","")) end
local function text(visible) return plain(raw(visible)) end
local function ready(rows)
    cache={state="ready",character_id=1,connection_id=1,alliance_id=5,characters=rows}
end
local function member(id,name,sector)
    return {id=id,name=name,sector=sector and 4765 or nil,sector_name=sector}
end
local initial=ui.stats.created
assert(adapter.Status():find("on",1,true))
adapter.StateChanged()
assert(reads==1 and ui.stats.created==initial) -- wait for authorized data
ready({member(1,"Self","Dau L-10"),member(2,"Munny","Dau M-10"),member(3,"SilverAce")})
adapter.StateChanged() -- shown automatically when ready
assert(adapter.Enable()) -- still idempotent
assert(ui.stats.appended==1 and text(true):find("SKYNET | ALLIANCE (2)",1,true))
assert(text(true):find("Munny - Dau M-10",1,true) and text(true):find("SilverAce - Unknown sector",1,true))
assert(not text(true):find("Self",1,true))
-- The passive panel uses only two native labels: its body contains
-- exactly the visible lines, so there are no blank row widgets.
local holder=ui.fields[ui.fields[ui.fields[anchor][1]][2]][2]
local left_slot,right_slot=ui.fields[holder][1],ui.fields[holder][2]
local box=ui.fields[ui.fields[left_slot][1]][1]
local function panel_count()
    return #ui.fields[left_slot]+#ui.fields[right_slot]
end
local labels=ui.fields[box]
assert(#labels==2 and plain(ui.fields[labels[2]].title)=="Munny - Dau M-10\nSilverAce - Unknown sector")
assert(adapter.Status():find("HUD.pluginlayer",1,true))
local made,writes,refreshes=ui.stats.created,ui.stats.writes,ui.stats.refreshed
adapter.StateChanged()
assert(ui.stats.created==made and ui.stats.writes==writes and ui.stats.refreshed==refreshes)
-- Rows move with the current cache, not a timer or native map.
local colored=member(2,"Munny","Odia A-1")
colored.faction_id,colored.guild_tag,colored.sector_faction_id=1,"FAMY",8
ready({colored,member(3,"Unknown")})
adapter.StateChanged()
assert(text(true):find("[FAMY] Munny - Odia A-1",1,true) and not text(false):find("SilverAce",1,true))
assert(raw(true):find("\127FF0000[FAMY] Munny\127B9F0F0 - \1272C3742Odia A-1\127B9F0F0\n\127B9F0F0Unknown",1,true))
-- Invalid metadata and controls never become native color escapes.
colored.guild_tag="BAD\127FF0000"
colored.name="Munny\127FF0000"
colored.sector_faction_id=9999
ready({colored})
adapter.StateChanged()
assert(text(true):find("Munny?FF0000 - Odia A-1",1,true))
assert(not raw(true):find("[BAD",1,true))
assert(raw(true):find(" - \127B9F0F0Odia A-1",1,true))
assert(ui.stats.created==made)
adapter.HUDHidden()
assert(text(false)=="")
ready({member(3,"SilverAce","Dau N-7")})
adapter.StateChanged()
assert(text(false)=="")
adapter.HUDShown()
assert(text(true):find("SilverAce - Dau N-7",1,true))
cache={state="paused"}
adapter.StateChanged()
assert(text(false)=="" and adapter.Status():find("roster: paused",1,true))
-- Ready with no other members is a visible, useful empty state.
ready({member(1,"Self")})
adapter.StateChanged()
assert(text(true):find("No other members online",1,true))
local many={}
for i=2,10 do many[#many+1]=member(i,"Pilot"..i,"Dau M-10") end
ready(many)
adapter.StateChanged()
assert(text(true):find("+ 3 more",1,true) and not text(false):find("Pilot8",1,true))
-- Both independently controlled displays may coexist on the same layer.
-- A member with an unknown location is still a useful sighting.
many[2].sector, many[2].sector_name = nil, nil
ready(many)
adapter.StateChanged()
local spots=run("Skynet/native_sightings_hud.lua")(new_panel, {
    GetSightings=function() return {state="ready",can_receive=true,sightings={
        {name="Self renamed",sector=4765,sector_name="Dau L-10",age_seconds=10,vo_character_id=42},
        {name="SELF",sector=4765,sector_name="Dau L-10",age_seconds=10},
        {name="pilot2",sector=4765,sector_name="Dau L-10",age_seconds=10,vo_character_id=70},
        {name="Pilot3",sector=4765,sector_name="Dau L-10",age_seconds=10,vo_character_id=71},
        {name="Pilot10",sector=4765,sector_name="Dau L-10",age_seconds=10,vo_character_id=72},
        {name="Visitor",sector=4765,sector_name="Dau L-10",age_seconds=10,vo_character_id=2},
    }} end,
    GetAccount=function() return {state="logged_in",character={name="Self",vo_character_id=42}} end,
    GetStanding=function() return {standing="kos"} end,
    GetPresence=function() return {state="ready",characters={{sector=4765,sector_faction_id=3}}} end,
}, function() return in_game end, output.character_label,
    function() return {} end, appearance.GetFaction,
    function() return {SetTimeout=function() end,Kill=function() end} end, nil, adapter.DisplayedLocations)
assert(spots.Status():find("on",1,true))
spots.StateChanged()
assert(#ui.fields[anchor]==1 and panel_count()==2)
assert(text(true):find("SKYNET | ALLIANCE",1,true) and text(true):find("SKYNET | SIGHTINGS",1,true))
assert(text(true):find("Visitor - Dau L-10 (10s) KOS",1,true))
assert(raw(true):find(" - \12700C864Dau L-10",1,true))
assert(text(true):find("SKYNET | SIGHTINGS (3)",1,true))
assert(not text(true):find("Self renamed",1,true) and not text(true):find("SELF -",1,true))
assert(not text(true):find("pilot2 - Dau L-10",1,true))
assert(text(true):find("Pilot3 - Dau L-10",1,true) and text(true):find("Pilot10 - Dau L-10",1,true))
-- Losing permission to see presence must restore the still-live contact.
cache={state="paused"}
adapter.StateChanged()
spots.StateChanged()
assert(text(true):find("pilot2 - Dau L-10",1,true))
ready(many)
adapter.StateChanged()
spots.StateChanged()
assert(not text(true):find("pilot2 - Dau L-10",1,true))
assert(spots.Disable() and #ui.fields[anchor]==1 and panel_count()==1 and not text(true):find("Visitor",1,true))
assert(spots.Enable() and panel_count()==2)
assert(adapter.Disable() and panel_count()==1 and text(true):find("Visitor",1,true))
spots.StateChanged()
assert(text(true):find("pilot2 - Dau L-10",1,true))
assert(not text(true):find("SKYNET | ALLIANCE",1,true))
assert(spots.Disable() and not ui.fields[anchor][1])
-- Enable in the opposite order; the same host is still used.
assert(spots.Status():find("off",1,true))
assert(spots.Enable() and #ui.fields[anchor]==1)
assert(adapter.Enable() and #ui.fields[anchor]==1)
spots.StateChanged()
assert(not text(true):find("pilot2 - Dau L-10",1,true))
assert(text(true):find("SKYNET | ALLIANCE",1,true) < text(true):find("SKYNET | SIGHTINGS",1,true))
-- Toggling just presence must keep it on the left after returning.
assert(adapter.Disable() and adapter.Enable())
spots.StateChanged()
assert(text(true):find("SKYNET | ALLIANCE",1,true) < text(true):find("SKYNET | SIGHTINGS",1,true))
assert(adapter.Disable() and spots.Disable() and not ui.fields[anchor][1])
-- Current HUD can change to a modern empty auxiliary box. Do not use
-- a busy box, a dialog, a navmap, or an old HUD's native controls.
local modern, aux=ui.hud("layer3_other2")
modern.layer3_other1=ui.widget("vbox",{ui.widget("label",{title="Existing native content"})})
env.HUD, anchor=modern,aux
ready({member(2,"Munny","Dau M-10")})
assert(adapter.Toggle())
assert(text(true):find("Munny - Dau M-10",1,true))
assert(adapter.Status():find("HUD.layer3_other2",1,true))
assert(ui.titles(modern.layer3_other1,true)=="Existing native content")
adapter.Disable()
assert(text(false)=="" and not ui.fields[aux][1])
env.HUD={targetshiptype=modern.targetshiptype,layer3_other1=modern.layer3_other1}
adapter.Enable()
assert(adapter.Status():find("no supported HUD layer",1,true))
in_game=false
local prior=ui.stats.writes
adapter.StopGame()
assert(ui.stats.writes==prior)
ui.finish()
print("Native presence HUD: passive widgets, live roster, empty state, limits, hide, access changes and auxiliary fallback: PASS")
