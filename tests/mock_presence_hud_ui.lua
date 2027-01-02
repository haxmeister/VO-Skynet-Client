-- Host-only IUP substitute for the passive presence panel. Real userdata
-- exercises the same type and parent checks as VO's Lua environment.
return function()
    local fields, handles = {}, {}
    local stats = {created=0, writes=0, refreshed=0, appended=0}
    local function widget(kind, props)
        local data = {kind=kind, visible="YES"}
        for k,v in pairs(props or {}) do data[k] = v end
        local w = assert(io.tmpfile())
        handles[#handles+1] = {w, debug.getmetatable(w)}
        fields[w] = data
        for _, c in ipairs(data) do assert(fields[c]); fields[c].parent=w end
        debug.setmetatable(w, {
            __index=function(_, key)
                assert(not data.destroyed, "destroyed native widget read")
                return data[key]
            end,
            __newindex=function(_, key, value)
                assert(not data.destroyed and (key=="title" or key=="visible"))
                stats.writes=stats.writes+1
                data[key]=value
            end,
        })
        stats.created=stats.created+1
        return w
    end
    local function detach(w)
        local d=assert(fields[w])
        assert(not d.destroyed)
        local p=fields[d.parent]
        assert(p)
        for i,c in ipairs(p) do
            if c==w then table.remove(p,i); break end
        end
        d.parent=nil
    end
    local function destroy(w)
        local data=assert(fields[w])
        assert(not data.destroyed and not data.parent)
        local function tree(d)
            d.destroyed=true
            for _, c in ipairs(d) do tree(fields[c]) end
        end
        tree(data)
    end
    local api = {
        GetType=function(w) local d=fields[w]; assert(d and not d.destroyed); return d.kind end,
        GetParent=function(w) local d=fields[w]; assert(d and not d.destroyed); return d.parent end,
        label=function(p) return widget("label",p) end,
        fill=function(p) return widget("fill",p) end,
        vbox=function(p) return widget("vbox",p) end,
        hbox=function(p) return widget("hbox",p) end,
        hudrightframe=function(p) return widget("frame",p) end,
        Append=function(p,w)
            assert(fields[p] and fields[w] and not fields[w].parent)
            table.insert(fields[p],w); fields[w].parent=p
            stats.appended=stats.appended+1
        end,
        Map=function(w) assert(fields[w] and fields[w].parent); return 0 end,
        Refresh=function(w) assert(fields[w] and not fields[w].destroyed); stats.refreshed=stats.refreshed+1 end,
        Detach=detach, Destroy=destroy,
        -- No dialogs, focus operations or game input callbacks.
        dialog=function() error("a HUD panel must never create a dialog") end,
        SetFocus=function() error("a HUD panel must never steal focus") end,
    }
    local function titles(root, visible_only)
        local result={}
        local function collect(w)
            local d=fields[w]
            if d.destroyed or (visible_only and d.visible=="NO") then return end
            if d.kind=="label" and d.title and d.title~="" then result[#result+1]=d.title end
            for _,c in ipairs(d) do collect(c) end
        end
        collect(root)
        return table.concat(result, "\n")
    end
    local function finish()
        for _, entry in ipairs(handles) do
            debug.setmetatable(entry[1],entry[2])
            entry[1]:close()
        end
    end
    local function hud(anchor_name)
        local anchor=widget("vbox",{})
        local result={targetshiptype=widget("label",{font=12,title="Native target"}),IsVisible=true}
        result[anchor_name or "pluginlayer"]=anchor
        return result, anchor
    end
    return {api=api, stats=stats, fields=fields, titles=titles, hud=hud, finish=finish, widget=widget}
end
