-- Optional intelligence and editor in the native character-info (K) dialog.
-- Use the verified title and permanent VO ID, never the current flight target.
-- The server's existing cache is our only source of standing/warranty data.
return function(session, make_timer, in_game, edits, report_error)
    local adapter = {}
    local records, limit = {}, 8
    local observing, stopped, timer, generation, timer_kind = false, false, nil, 0, nil
    local evaluate, handle_action
    local amber = "255 180 85"
    local colors = {ally="116 222 134", kos="255 98 98", neutral="195 213 220",
        unknown="195 213 220"}
    local names = {ally="Ally", kos="KOS", neutral="Neutral", unknown="Unknown"}

    local function get(fn)
        local ok, result = pcall(fn)
        if ok then return result end
    end

    local function call(fn, ...)
        local ok, result = pcall(fn, ...)
        return ok and result ~= false, result
    end

    local function live_game()
        return not stopped and in_game()
    end

    local function capabilities()
        if not live_game() then return end
        local api = get(function() return iup end)
        if not api then return end
        for _, name in ipairs({"GetType", "GetParent", "label", "vbox",
            "stationsubsubframebg", "Append", "Map", "Refresh", "Detach", "Destroy"}) do
            if type(get(function() return api[name] end)) ~= "function" then return end
        end
        return api
    end

    local function kind(api, w, expected)
        return type(w) == "userdata" and get(function() return api.GetType(w) end) == expected
    end

    local function child(w, index)
        return get(function() return w[index] end)
    end

    local function layout(api, clearing)
        if not live_game() then return end
        local menu = get(function() return CharInfoMenu end)
        if not kind(api, menu, "dialog") or get(function() return menu.visible end) ~= "YES" then return end
        local function at(w, i, expected)
            local c = w and child(w, i)
            if type(c) ~= "userdata" or get(function() return api.GetParent(c) end) ~= w then return end
            if not expected or kind(api, c, expected) then return c end
        end
        local top = at(menu, 1)
        local outer = at(top, 1, "frame")
        local inner = at(outer, 1, "frame")
        local main = at(inner, 1, "vbox")
        local header = at(main, 1, "vbox")
        local title = at(header, 1, "label")
        local details = at(main, 2, "vbox")
        local split = at(details, 1, "hbox")
        local statistics = at(split, 1, "vbox")
        local stat_title = at(statistics, 1, "label")
        local stat_body = at(statistics, 2, "multiline")
        local column = at(split, 2, "vbox")
        local heading = at(column, 1, "label")
        local factions = at(column, 2, "vbox")
        if clearing then
            if heading and factions and get(function() return heading.title end) == "Faction Standings:" then
                return {api=api, menu=menu, column=column}
            end
            return
        end
        local actions = at(main, 3, "vbox")
        local buttons1 = at(actions, 1, "hbox")
        local buttons2 = at(actions, 2, "hbox")
        local give = at(buttons1, 1, "button")
        local close = at(buttons2, 6, "button")
        if not title or not stat_title or not stat_body or not heading or not factions
            or not give or not close
            or get(function() return stat_title.title end) ~= "Statistics:"
            or get(function() return heading.title end) ~= "Faction Standings:"
            or get(function() return give.title end) ~= "Give Money"
            or get(function() return close.title end) ~= "Close" then return end
        local anchors = {top, outer, inner, main, header, title, details, split,
            statistics, stat_title, stat_body, heading, factions, actions, buttons1, buttons2, give, close}
        return {api=api, menu=menu, column=column, title=title, heading=heading,
            buttons1=buttons1, native_button=give, anchors=anchors}
    end

    local function same(r, current)
        if not current or r.menu ~= current.menu or r.column ~= current.column then return false end
        for i, w in ipairs(r.anchors) do if current.anchors[i] ~= w then return false end end
        return true
    end

    local function valid_id(id)
        return type(id) == "number" and id >= 1 and id <= 999999999999999 and id == math.floor(id)
    end

    local function identity(r)
        local raw = get(function() return r.title.title end)
        if type(raw) ~= "string" or #raw > 256 then return end
        local body = raw:gsub("\127%x%x%x%x%x%x", ""):match("^Information for (.+)$")
        if not body or body:find("[%z\1-\31\127]") or body:match("^%s") or body:match("%s$")
            or body:sub(1,1) == "*" then return end
        local tag, bare = body:match("^%[([^%[%]]+)%] (.+)$")
        if bare and bare:sub(1,1) == "*" then return end
        local name, id, ambiguous
        local function candidate(value, guild)
            local found = get(function() return GetCharacterIDByName(value) end)
            if not valid_id(found) or get(function() return GetPlayerName(found) end) ~= value then return end
            if guild and get(function() return GetGuildTag(found) end) ~= guild then return end
            if id and (id ~= found or name ~= value) then ambiguous = true; return end
            name, id = value, found
        end
        candidate(body)
        if tag and #tag <= 32 then candidate(bare, tag) end
        if ambiguous or not id then return end
        local own = get(function() return GetCharacterID() end)
        if not valid_id(own) or own == id then return end
        -- The live probe verified round-trip and radar agreement. Until
        -- out-of-sector identity is independently verified, fail closed.
        local matched, conflict, count = false, false, 0
        local ok = pcall(function()
            ForEachPlayer(function(player)
                count = count + 1
                if count <= 2048 and valid_id(player) and GetPlayerName(player) == name then
                    if player == id then matched = true else conflict = true end
                end
            end)
        end)
        if not ok or count > 2048 or not matched or conflict
            or not same(r, layout(r.api)) or get(function() return r.title.title end) ~= raw then return end
        return name, id, raw
    end

    local function members(api, node)
        if not node or not kind(api, node.handle, node.class) then return false end
        if node.children then
            for i, sub in ipairs(node.children) do
                if child(node.handle, i) ~= sub.handle
                    or get(function() return api.GetParent(sub.handle) end) ~= node.handle
                    or not members(api, sub) then return false end
            end
            if child(node.handle, #node.children + 1) ~= nil then return false end
        end
        return true
    end

    local function attached(r, current)
        if not r.tree or not current or r.menu ~= current.menu or r.column ~= current.column then return false end
        local group = r.tree.handle
        local third = child(r.column, 3)
        return (third == nil or third == group) and child(r.column, 4) == nil
            and get(function() return r.api.GetParent(group) end) == r.column and members(r.api, r.tree)
    end

    local function find(current)
        if current then
            for _, r in ipairs(records) do
                if current.menu == r.menu and current.column == r.column then return r end
            end
        end
    end

    local function same_binding(a,b)
        return a and b and a.id==b.id and a.name==b.name and a.raw==b.raw
            and a.scope.connection_id==b.scope.connection_id
            and a.scope.character_id==b.scope.character_id and a.scope.alliance_id==b.scope.alliance_id
    end

    -- Only called with a verified owned tree and current column.
    local function close_chooser(r)
        r.chooser_binding=nil
        if r.chooser and get(function() return r.chooser.visible end)~="NO" then
            call(function() r.chooser.visible="NO" end)
            return true
        end
        return false
    end

    local function clear(r, current)
        r.binding, r.chooser_binding = nil,nil
        if not attached(r, current) then return false end
        local changed = close_chooser(r)
        for _, w in pairs(r.buttons or {}) do
            if get(function() return w.active end)~="NO" then
                call(function() w.active="NO" end)
                changed=true
            end
        end
        if get(function() return r.tree.handle.visible end) ~= "NO" then
            call(function() r.tree.handle.visible = "NO" end)
            changed = true
        end
        for _, w in ipairs({r.standing, r.warranty}) do
            if get(function() return w.title end) ~= "" then
                call(function() w.title = "" end)
                changed = true
            end
        end
        if changed then call(r.api.Refresh, r.column) end
        if not attached(r, layout(r.api, true)) then return false end
        return get(function() return r.tree.handle.visible end) == "NO"
            and get(function() return r.standing.title end) == ""
            and get(function() return r.warranty.title end) == ""
    end

    local function clear_current()
        local api = capabilities()
        local current = api and layout(api, true)
        local r = find(current)
        if r then clear(r, current) end
    end

    local function remove(r, current)
        if not attached(r, current) or not call(r.api.Detach, r.tree.handle) then return false end
        local ok, p = pcall(r.api.GetParent, r.tree.handle)
        if not ok or p ~= nil or not same(r, layout(r.api)) or child(r.column, 3) ~= nil
            or not members(r.api, r.tree) then return false end
        if not call(r.api.Destroy, r.tree.handle) then return false end
        r.tree, r.ready = nil, false
        call(r.api.Refresh, r.column)
        return true
    end

    local function dimensions(value)
        if type(value)~="string" then return end
        local w,h=value:match("^%s*(%d+)%s*[xX]%s*(%d+)%s*$")
        w,h=tonumber(w),tonumber(h)
        if w and h and w>0 and h>0 and w<math.huge and h<math.huge then return w,h end
    end

    local function align(r)
        if not r.primary then return true end
        local function measurements(key)
            local minw,minh,maxw,maxh
            for _, b in ipairs(r.primary) do
                local w,h=dimensions(get(function() return b[key] end))
                if not w then return end
                minw,minh,maxw,maxh=math.min(minw or w,w),math.min(minh or h,h),
                    math.max(maxw or w,w),math.max(maxh or h,h)
            end
            return maxw,maxh,maxw-minw<=1 and maxh-minh<=1
        end
        local function set_all(key,value)
            if not attached(r,layout(r.api)) then return false end
            for _, b in ipairs(r.primary) do
                if not call(function() b[key]=value end) then return false end
            end
            return call(r.api.Refresh,r.column) and attached(r,layout(r.api))
        end
        local width,height,equal=measurements("rastersize")
        if not width then return attached(r,layout(r.api)) end
        if not equal then
            if not set_all("rastersize",width.."x"..height) and not attached(r,layout(r.api)) then return false end
            width,height,equal=measurements("rastersize")
            if not equal then
                local w,h=measurements("size")
                if w then
                    if not set_all("size",w.."x"..h) and not attached(r,layout(r.api)) then return false end
                    width,height,equal=measurements("rastersize")
                end
            end
        end
        if equal then
            if not set_all("expand","HORIZONTAL") and not attached(r,layout(r.api)) then return false end
            local _,_,expanded=measurements("rastersize")
            if not expanded then
                if not set_all("expand","NO") and not attached(r,layout(r.api)) then return false end
            end
        end
        return attached(r,layout(r.api))
    end

    local function create(r)
        if #records >= limit or child(r.column, 3) ~= nil then return end
        records[#records+1] = r
        local api, roots, created = r.api, {}, {}
        local function discard()
            for node in pairs(roots) do
                local ok, p = pcall(api.GetParent, node.handle)
                if ok and p == nil and members(api, node) then call(api.Destroy, node.handle) end
            end
        end
        local function make(class, opts, children, constructor)
            for i, sub in ipairs(children or {}) do
                local ok, parent = pcall(api.GetParent, sub.handle)
                if not roots[sub] or not ok or parent ~= nil or not members(api, sub) then return end
                opts[i] = sub.handle
            end
            local w = get(function() return api[constructor or class](opts) end)
            if constructor == "stationsubsubframebg" then
                local actual = type(w) == "userdata" and get(function() return api.GetType(w) end)
                if actual ~= "frame" and actual ~= "vbox" and actual ~= "hbox" and actual ~= "cbox" then return end
                class = actual
            end
            if not kind(api, w, class) or created[w] then return end
            local ok, p = pcall(api.GetParent, w)
            if not ok or p ~= nil then return end
            local node = {class=class, handle=w, children=children}
            created[w] = true
            if not members(api, node) then return end
            for _, sub in ipairs(children or {}) do roots[sub] = nil end
            roots[node] = true
            return node
        end
        local font = get(function() return r.heading.font end)
        if type(font) ~= "string" and type(font) ~= "number" then font = nil end
        if type(font) == "string" and (#font == 0 or #font > 128 or font:find("[%c\127]")) then font = nil end
        local function label(text, color)
            return make("label", {title=text, font=font, fgcolor=color, expand="HORIZONTAL"})
        end
        local native_gap = get(function() return r.buttons1.gap end)
        local gap = tonumber(native_gap)
        if not gap or not (gap > 0 and gap < math.huge) then
            local raster = get(function() return r.heading.rastersize end)
            local height = type(raster) == "string" and tonumber(raster:match("^%s*%d+%s*[xX]%s*(%d+)%s*$"))
            gap = height and height > 0 and math.max(1, math.floor(height/3+0.5)) or nil
        end
        local padding = gap and math.ceil(gap*1.5)
        local margin = padding and padding .. "x" .. padding or nil
        local spacer, heading, standing, warranty = label(" ", colors.neutral),
            label("SKYNET", amber), label("", colors.neutral), label("", amber)
        local contents = {heading,standing,warranty}
        if spacer and heading and standing and warranty and edits
            and type(get(function() return api.stationbutton end))=="function"
            and type(get(function() return api.hbox end))=="function" then
            -- Buttons use the mapped native interaction button's size,
            -- then the successful measured grid approach from TargetProbe.
            local button_font=get(function() return r.native_button.font end)
            if type(button_font)~="string" and type(button_font)~="number" then button_font=nil end
            local size=get(function() return r.native_button.size end)
            local raster=get(function() return r.native_button.rastersize end)
            local buttons, primary = {}, {}
            local function button(title,operation,main)
                local opts={title=title,active="NO",expand="NO",font=button_font,
                    action=function()
                        local ok=pcall(handle_action,r,operation)
                        if not ok and report_error then pcall(report_error,"Skynet control unavailable; reopen K") end
                        return get(function() return api.DEFAULT end)
                    end}
                if dimensions(size) then opts.size=size
                elseif dimensions(raster) then opts.rastersize=raster end
                local node=make("button",opts,nil,"stationbutton")
                if node then
                    buttons[operation]=node.handle
                    if main then primary[#primary+1]=node.handle end
                end
                return node
            end
            local function row(left,right)
                if not left or not right then return end
                local children={left,right}
                if type(get(function() return api.fill end))=="function" then
                    local fill=make("fill",{})
                    if not fill then return end
                    children[3]=fill
                end
                return make("hbox",{expand="HORIZONTAL",gap=gap},children)
            end
            local row1=row(button("Ally","ally",true),button("Neutral","neutral",true))
            local row2=row(button("KOS","kos",true),button("Clear","clear",true))
            local row3=row(button("Grant...","grant",true),button("Revoke","revoke",true))
            local separator=label(" ",colors.neutral)
            if row1 and row2 and row3 and separator then
                contents={heading,standing,row1,row2,separator,warranty,row3}
                r.buttons,r.primary=buttons,primary
                -- An inline native chooser avoids an unverified modal
                -- show/hide API and remains compact until Grant is clicked.
                if type(get(function() return api.text end))=="function"
                    and type(get(function() return api.list end))=="function" then
                    local amount=make("text",{value="1",visiblecolumns=6,expand="HORIZONTAL",font=font})
                    local unit=make("list",{"Seconds","Minutes","Hours","Days",dropdown="YES",
                        value="3",expand="HORIZONTAL",font=font})
                    local fields=amount and unit and make("hbox",{expand="HORIZONTAL",gap=gap},{amount,unit})
                    local caption=label("Duration:",colors.neutral)
                    local hint=label("Adds time to an active warranty.",colors.neutral)
                    local confirm=row(button("Confirm Grant","confirm"),button("Cancel","cancel"))
                    local chooser=fields and caption and hint and confirm and make("vbox",
                        {expand="HORIZONTAL",gap=gap,visible="NO"},{caption,fields,hint,confirm})
                    if chooser then
                        contents[#contents+1]=chooser
                        r.chooser,r.amount,r.unit=chooser.handle,amount.handle,unit.handle
                    else
                        buttons.confirm,buttons.cancel=nil,nil
                    end
                end
            end
            -- If any optional constructor failed, retain read-only
            -- labels (or the verified primary controls) without attaching
            -- a partial chooser. Only discard proven detached extras.
            local keep={[spacer]=true}
            for _,node in ipairs(contents) do keep[node]=true end
            for node in pairs(roots) do
                if not keep[node] then
                    local ok,p=pcall(api.GetParent,node.handle)
                    if ok and p==nil and members(api,node) then call(api.Destroy,node.handle) end
                    roots[node]=nil
                end
            end
        end
        local content = spacer and heading and standing and warranty and make("vbox",
            {expand="HORIZONTAL", gap=gap and math.max(1,math.floor(gap/2+0.5)), margin=margin},contents)
        local frame = content and make("frame", {expand="HORIZONTAL"}, {content}, "stationsubsubframebg")
        local tree = frame and make("vbox", {expand="HORIZONTAL", gap=0, margin="0x0", visible="NO"},
            {spacer, frame})
        if not tree then discard(); return end
        r.tree, r.standing, r.warranty = tree, standing.handle, warranty.handle
        -- Never append if the dialog changed during construction.
        if not same(r, layout(api)) or child(r.column,3) ~= nil then discard(); r.tree = nil; return end
        local ok = call(api.Append, r.column, tree.handle)
        if not ok or not attached(r, layout(api)) then
            if attached(r, layout(api)) then clear(r, layout(api)); remove(r, layout(api))
            else
                local read_ok, p = pcall(api.GetParent, tree.handle)
                if read_ok and p == nil and same(r, layout(api)) and members(api,tree) then discard() end
            end
            -- Do not dereference a failed or uncertain owned subtree later.
            r.tree = nil
            return
        end
        local mapped, result = call(api.Map, tree.handle)
        if not mapped or (type(result) == "number" and result ~= 0)
            or not call(api.Refresh, r.column) or not attached(r, layout(api)) then
            clear(r, layout(api)); remove(r, layout(api))
            r.tree = nil
            return
        end
        if not align(r) then
            clear(r,layout(api,true)); remove(r,layout(api))
            r.tree=nil
            return
        end
        r.ready = true
        return r
    end

    local function context()
        local prefs = session.GetRemoteSettings()
        local scope = session.GetStandings()
        local account = session.GetAccount()
        if account.state ~= "logged_in" or not account.character
            or account.connection_id ~= scope.connection_id or account.character.id ~= scope.character_id
            or account.character.vo_character_id ~= get(function() return GetCharacterID() end)
            or prefs.state ~= "ready" or scope.state ~= "ready"
            or not prefs.character.show_target_standing
            or prefs.connection_id ~= scope.connection_id or prefs.character_id ~= scope.character_id then return end
        return scope
    end

    local function duration(seconds)
        local total = math.floor(seconds)
        local hours = math.floor(total/3600)
        if hours >= 24 then
            return string.format("%.0fd %02.0fh %02.0fm", math.floor(hours/24), hours%24, math.floor(total/60)%60)
        end
        return string.format("%02d:%02d:%02d", hours, math.floor(total/60)%60, total%60)
    end

    local function display(r, current, entry, binding)
        if not attached(r,current) or get(function() return current.title.title end) ~= binding.raw then return false end
        local base = entry and entry.standing or "unknown"
        if not names[base] then return false end
        local warranty = "Warranty: None"
        if entry and entry.warranty_expires_at then
            local remaining = entry.warranty_remaining_seconds
            if type(remaining) ~= "number" or remaining < 0 or remaining == math.huge or remaining ~= remaining then
                warranty = "Warranty: Status unavailable"
            elseif remaining > 0 then warranty = "Warranty: " .. duration(remaining) .. " (Protected)"
            else warranty = "Warranty: Expired" end
        end
        local changed = false
        local function set(w, key, val)
            if get(function() return w[key] end) == val then return true end
            changed = true
            return call(function() w[key] = val end)
        end
        if not set(r.standing,"title","Standing: " .. names[base])
            or not set(r.standing,"fgcolor",colors[base])
            or not set(r.warranty,"title",warranty)
            or not set(r.warranty,"fgcolor",entry and entry.effective_standing == "protected" and amber or colors.neutral)
            or not set(r.tree.handle,"visible","YES") then return false end
        if r.buttons then
            local standing_allowed,warranty_allowed=edits.Allowed(binding.scope)
            local available=session.Status().pending==0
            if not same_binding(r.chooser_binding,binding) or not warranty_allowed then
                if close_chooser(r) then changed=true end
            end
            for _,operation in ipairs({"ally","neutral","kos","clear","grant","revoke","confirm","cancel"}) do
                local w=r.buttons[operation]
                if w then
                    local enabled
                    if operation=="grant" then enabled=available and warranty_allowed and r.chooser~=nil and not r.chooser_binding
                    elseif operation=="revoke" then enabled=available and warranty_allowed
                    elseif operation=="confirm" then enabled=available and warranty_allowed and r.chooser_binding~=nil
                    elseif operation=="cancel" then enabled=r.chooser_binding~=nil
                    else enabled=available and standing_allowed end
                    if not set(w,"active",enabled and "YES" or "NO") then return false end
                end
            end
        end
        if changed and not call(r.api.Refresh,r.column) then return false end
        local fresh = layout(r.api)
        local verified=attached(r,fresh) and same(current,fresh) and get(function() return current.title.title end) == binding.raw
            and get(function() return r.standing.title end) == "Standing: " .. names[base]
            and get(function() return r.warranty.title end) == warranty
            and get(function() return r.tree.handle.visible end) == "YES"
        r.binding=verified and binding or nil
        return verified
    end

    local function error_message(message)
        if report_error then pcall(report_error,message) end
    end

    -- Re-resolve the current displayed character at every click. A
    -- confirmation must still refer to the same character and alliance
    -- as when the chooser opened. Never fall back to the radar target.
    handle_action=function(r,operation)
        if not live_game() or not edits or not r.ready or not r.binding then return end
        local current=layout(r.api)
        if not attached(r,current) or get(function() return r.tree.handle.visible end)~="YES" then return end
        if operation=="cancel" then
            close_chooser(r)
            call(r.api.Refresh,r.column)
            return
        end
        local scope=context()
        local name,id,raw
        if scope then name,id,raw=identity(current) end
        local binding=name and {name=name,id=id,raw=raw,scope=scope}
        if not same_binding(binding,r.binding) then
            clear(r,layout(r.api,true))
            error_message("Character or alliance changed; reopen the Skynet panel")
            return
        end
        local standing,warranty=edits.Allowed(scope)
        if operation=="grant" or operation=="confirm" or operation=="revoke" then
            if not warranty then error_message("Alliance warranty edit permission required"); return end
        elseif not standing then error_message("Alliance standing edit permission required"); return end
        if session.Status().pending~=0 then error_message("Wait for the pending Skynet request before editing"); return end
        if operation=="grant" then
            if not r.chooser then error_message("Native duration chooser unavailable"); return end
            if same_binding(r.chooser_binding,binding) and get(function() return r.chooser.visible end)=="YES" then return end
            if not call(function() r.amount.value="1" end) or not call(function() r.unit.value="3" end)
                or not call(function() r.chooser.visible="YES" end)
                or not call(function() r.buttons.confirm.active="YES" end)
                or not call(function() r.buttons.cancel.active="YES" end)
                or not call(function() r.buttons.grant.active="NO" end)
                or not call(r.api.Refresh,r.column)
                or not attached(r,layout(r.api)) or get(function() return r.chooser.visible end)~="YES"
                or tostring((get(function() return r.amount.value end)))~="1"
                or tostring((get(function() return r.unit.value end)))~="3" then
                if attached(r,layout(r.api,true)) then close_chooser(r); call(r.api.Refresh,r.column) end
                error_message("Native duration chooser unavailable")
                return
            end
            r.chooser_binding=binding
            return
        end
        local seconds
        if operation=="confirm" then
            if not r.chooser or not same_binding(binding,r.chooser_binding)
                or get(function() return r.chooser.visible end)~="YES" then return end
            seconds=edits.Duration(get(function() return r.amount.value end),
                get(function() return r.unit.value end))
            if not seconds then error_message("Enter a positive whole duration, at most 315360000 seconds"); return end
            operation="grant"
        end
        local ok,err=edits.Send(scope,name,id,operation,seconds)
        if not ok then error_message(err or "Skynet edit could not be sent"); return end
        -- Never optimistically edit the cache. A committed server change
        -- will update the displayed record through the normal cache event.
        if attached(r,layout(r.api,true)) then
            close_chooser(r)
            for _,w in pairs(r.buttons or {}) do call(function() w.active="NO" end) end
            call(r.api.Refresh,r.column)
        end
    end

    local function cancel()
        generation = generation + 1
        local old = timer
        timer, timer_kind = nil, nil
        if old then pcall(function() old:Kill() end) end
    end

    local function schedule(delay, retry)
        cancel()
        local token, next_timer = generation, get(make_timer)
        if not next_timer then return false end
        timer, timer_kind = next_timer, delay < 1000 and "settle" or "poll"
        local ok, result = pcall(function()
            return next_timer:SetTimeout(delay,function()
                if generation ~= token or timer ~= next_timer or not live_game() then return end
                timer, timer_kind = nil, nil
                if not pcall(evaluate,retry) then pcall(clear_current); observing = false end
            end)
        end)
        if not ok or result == false then cancel(); return false end
        return true
    end

    evaluate = function(retry)
        if not observing or not live_game() then return end
        local api = capabilities()
        local current = api and layout(api)
        if not current then
            clear_current()
            if retry and api and schedule(175,false) then return end
            observing = false
            return
        end
        local r = find(current)
        local scope = context()
        if not scope and edits then edits.Invalidate() end
        local name, id, raw
        if scope then name,id,raw = identity(current) end
        local entry, err
        if name then entry,err = session.GetStanding(id) end
        if not name or err then
            if r then clear(r,current) end
        else
            if not r then r = create(current) end
            local fresh, access = layout(api), context()
            if r and r.ready then
                if not same(current,fresh) or not access
                    or access.connection_id ~= scope.connection_id or access.character_id ~= scope.character_id
                    or access.alliance_id ~= scope.alliance_id or access.revision ~= scope.revision
                    or not display(r,fresh,entry,{name=name,id=id,raw=raw,scope=scope}) then
                    clear(r,layout(api,true))
                elseif edits and r.buttons then edits.Observe(scope) end
            end
        end
        -- One local timer only while a recognized K dialog is open.
        -- It verifies the displayed name again, updates expiry, and stops
        -- when the window closes even if a Close button emits no event.
        if not schedule(1000,false) and r then clear(r,layout(api)) end
    end

    function adapter.Toggle()
        if not live_game() then return end
        if edits then edits.Open() end
        -- Clear an existing visible row immediately, then let VO settle
        -- the new title. Never touch a closed or replaced dialog.
        local api = capabilities()
        local current = api and layout(api,true)
        local r = find(current)
        if r then clear(r,current) end
        observing = api ~= nil
        if observing and not schedule(125,true) then observing = false end
    end

    function adapter.RequestResult(data)
        if edits and live_game() then edits.Result(data) end
    end

    function adapter.StateChanged()
        if not live_game() then return end
        if edits and not context() then edits.Invalidate() end
        if not observing or timer_kind == "settle" then return end
        cancel()
        if not pcall(evaluate,false) then pcall(clear_current); observing = false end
    end

    function adapter.Reset()
        if edits then edits.Invalidate() end
        cancel()
        observing = false
        if live_game() then clear_current() end
    end

    function adapter.Stop()
        if edits then edits.Invalidate() end
        stopped = true
        cancel()
        observing = false
        -- VO can destroy native handles before UNLOAD_INTERFACE.
        records = {}
    end

    return adapter
end
