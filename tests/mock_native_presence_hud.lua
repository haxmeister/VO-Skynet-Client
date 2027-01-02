local restricted=dofile("tests/restricted_loader.lua")
local ui=dofile("tests/mock_presence_hud_ui.lua")()
local run,env=restricted({iup=ui.api})
local in_game, reads=true,0
local cache={state="not_logged_in"}
local hud,anchor=ui.hud()
env.HUD=hud
local adapter=run("Skynet/native_presence_hud.lua")({
    GetPresence=function() reads=reads+1; return cache end
},function() return in_game end)
local function text(visible) return ui.titles(anchor,visible) end
local function ready(rows)
    cache={state="ready",character_id=1,connection_id=1,alliance_id=5,characters=rows}
end
local function member(id,name,sector)
    return {id=id,name=name,sector=sector and 4765 or nil,sector_name=sector}
end
ready({member(1,"Self","Dau L-10"),member(2,"Munny","Dau M-10"),member(3,"SilverAce")})
local initial=ui.stats.created
adapter.StateChanged()
assert(reads==0 and ui.stats.created==initial)
assert(adapter.Enable())
assert(ui.stats.appended==1 and text(true):find("SKYNET | ALLIANCE (2)",1,true))
assert(text(true):find("Munny - Dau M-10",1,true) and text(true):find("SilverAce - Unknown sector",1,true))
assert(not text(true):find("Self",1,true))
-- The passive panel uses only two native labels: its body contains
-- exactly the visible lines, so there are no blank row widgets.
local box=ui.fields[ui.fields[ui.fields[ui.fields[anchor][1]][2]][2]][1]
local labels=ui.fields[box]
assert(#labels==2 and ui.fields[labels[2]].title=="Munny - Dau M-10\nSilverAce - Unknown sector")
assert(adapter.Status():find("HUD.pluginlayer",1,true))
local made,writes,refreshes=ui.stats.created,ui.stats.writes,ui.stats.refreshed
adapter.StateChanged()
assert(ui.stats.created==made and ui.stats.writes==writes and ui.stats.refreshed==refreshes)
-- Rows move with the current cache, not a timer or native map.
ready({member(2,"Munny","Odia A-1")})
adapter.StateChanged()
assert(text(true):find("Munny - Odia A-1",1,true) and not text(false):find("SilverAce",1,true))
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
assert(adapter.Toggle() and text(false)=="" and not ui.fields[anchor][1])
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
