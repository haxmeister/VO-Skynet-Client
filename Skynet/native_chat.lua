-- Optional adapter for the native VO chat widgets. No additional UI
-- library is loaded. Only touch recognized, currently exposed handles.
-- The core remains usable when the ordinary plugin API is unavailable.
return function(send, report, report_error, in_game, chat_prompt)
    local adapter = {}
    local roots = {
        station = function() return StationChatArea end,
        pda = function() return PDAChatArea end,
    }
    local labels = {"sector", "channel", "group", "guild", "system"}
    local channels = {
        {id = "public", title = "Public", token = chat_prompt("public"), opener = "say_public"},
        {id = "alliance", title = "Alliance", token = chat_prompt("alliance"), opener = "say_alliance"},
    }
    local records = {}
    local wanted, running, poll, opener = true, false, nil, nil

    local function get(fn)
        local ok, value = pcall(fn)
        if ok then return value end
    end

    local function call(fn, ...)
        local ok, value = pcall(fn, ...)
        return ok and value ~= false, value
    end

    local function kill(timer)
        if timer then pcall(function() timer:Kill() end) end
    end

    local function toggle(value)
        if value == "ON" or value == "YES" or value == "1" or value == 1 or value == true then
            return true
        elseif value == "OFF" or value == "NO" or value == "0" or value == 0 or value == false then
            return false
        end
    end

    local function general_entry()
        return get(function() return GeneralChatPanel.chatentry end)
    end

    local function handles(which)
        local root = get(roots[which])
        if not root then return end
        local row = get(function() return root[1][1][1][1] end)
        local radio = get(function() return root[1][1][1] end)
        local entry = get(function() return root[2][2] end)
        return row, radio, entry
    end

    local function active_screen()
        local general = general_entry()
        if not general then return end
        for which in pairs(roots) do
            local row, radio, entry = handles(which)
            if entry == general and row and radio then return which, row, radio, entry end
        end
    end

    local function capabilities()
        local api = get(function() return iup end)
        if not api then return end
        for _, name in pairs({"GetType", "stationtoggle", "Append", "Map", "Refresh", "Detach", "Destroy"}) do
            if type(get(function() return api[name] end)) ~= "function" then return end
        end
        if type(get(function() return api.IGNORE end)) ~= "number"
            or type(get(function() return api.DEFAULT end)) ~= "number" then return end
        return api
    end

    local function native_state(r)
        local selected, count = nil, 0
        for i = 1, 5 do
            local w = get(function() return r.row[i] end)
            if not w or get(function() return r.api.GetType(w) end) ~= "toggle" then return end
            if r.native[i] and r.native[i] ~= w then return end
            local title = get(function() return w.title end)
            if type(title) ~= "string" then return end
            title = string.lower(string.gsub(string.gsub(title, "\127%x%x%x%x%x%x", ""), "&", ""))
            title = string.gsub(title, "^%s*(.-)%s*$", "%1")
            if title ~= labels[i] then return end
            local on = toggle(get(function() return w.value end))
            if on == nil then return end
            if on then count, selected = count + 1, labels[i] end
            r.native[i] = w
        end
        if count == 1 then return selected end
        if count == 0 then return "none" end
    end

    local function current(r)
        local row, _, entry = handles(r.which)
        return row == r.row and entry == r.entry
    end

    local function selection(r)
        if not current(r) then return end
        local native = native_state(r)
        if not native then return end
        local custom, count = nil, 0
        for i = 1, #r.widgets do
            local on = toggle(get(function() return r.widgets[i].value end))
            if on == nil then return end
            if on then custom, count = channels[i].id, count + 1 end
        end
        if native ~= "none" and count == 0 then return "native" end
        if native == "none" and count == 1 then return custom end
    end

    local function cancel_clear(r)
        local timer = r.clear
        r.clear = nil
        kill(timer)
    end

    local function defer_clear(r, text, channel)
        local timer = get(function() return Timer() end)
        if not timer then report_error("Chat sent; clear the field before changing channels"); return end
        r.clear = timer
        local armed = call(function()
            return timer:SetTimeout(120, function()
                if r.clear ~= timer then return end
                r.clear = nil
                if not running or not current(r)
                    or general_entry() ~= r.entry or selection(r) ~= channel
                    or get(function() return r.entry.action end) ~= r.wrapper then return end
                local value = get(function() return r.entry.value end)
                if value == text then
                    r.clearing = true
                    call(function() r.entry.value = "" end)
                    r.clearing = false
                    value = get(function() return r.entry.value end)
                end
                if value == "" then r.draft, r.stale = nil, nil
                else report_error("Chat sent; clear the field before changing channels") end
            end)
        end)
        if not armed then
            cancel_clear(r)
            report_error("Chat sent; clear the field before changing channels")
        end
    end

    -- Keep an unsent custom draft out of the native sender, even if the
    -- player clicks a different channel or the Skynet connection fails.
    local function action(r, self, ...)
        local ignore, default = r.api.IGNORE, r.api.DEFAULT
        if self ~= r.entry or r.clearing then return ignore end
        local key, after = ...
        local enter = type(key) == "number" and (key == 13 or key == get(function() return r.api.K_CR end))
        local route = selection(r)
        if not route then return ignore end
        -- Leave ordinary native input completely alone when no custom
        -- draft or deferred clear is owned by this adapter.
        if route == "native" and not r.draft and not r.clear then
            return r.original(self, ...)
        end
        local value = get(function() return self.value end)
        if type(value) ~= "string" then return ignore end
        if r.clear and enter then return ignore end
        if r.clear then cancel_clear(r) end
        if value == "" and (not enter or after == "") then r.draft, r.stale = nil, nil end
        if route == "native" and not r.draft then return r.original(self, ...) end
        if route ~= "native" and not r.draft and (value ~= "" or (type(after) == "string" and after ~= "")) then
            r.draft = route
        end
        if not enter then
            -- Native editing is OK; do not run native submission code while
            -- a Skynet route or a protected draft is active.
            return default
        end
        if r.stale then
            report_error("Clear the Skynet draft from the previous login before sending")
            return ignore
        end
        if route == "native" or (r.draft and r.draft ~= route) then
            report_error("Clear the Skynet draft before changing chat channels")
            return ignore
        end
        if not running or r.broken or not in_game() or general_entry() ~= r.entry then
            report_error("Skynet chat unavailable; message not sent")
            return ignore
        end
        if value == "" then return ignore end
        if type(after) ~= "string" or after ~= value then
            report_error("Skynet chat input changed; message not sent")
            return ignore
        end
        -- Do not treat a slash command (possibly containing credentials)
        -- as a chat message. Use the game console for commands instead.
        if string.match(value, "^%s*/") then
            report_error("Use the game console for slash commands while Skynet chat is selected")
            return ignore
        end
        local ok, id, err = pcall(send, route, value)
        if not ok or not id then
            report_error("Chat not sent: " .. (ok and tostring(err or "request rejected") or "request failed"))
            return ignore
        end
        -- IGNORE consumes Enter. Setting VALUE inside this action is
        -- undone by VO; the delayed clear was verified in ChatProbe.
        defer_clear(r, value, route)
        return ignore
    end

    local function destroy_unattached(api, widgets)
        for i = 1, #widgets do call(api.Destroy, widgets[i]) end
    end

    local function install(which, row, radio, entry, api)
        if get(function() return api.GetType(row) end) ~= "hbox"
            or get(function() return api.GetType(radio) end) ~= "radio"
            or get(function() return api.GetType(entry) end) ~= "text"
            or get(function() return row[6] end) then return end
        local original = get(function() return entry.action end)
        if type(original) ~= "function" then return end
        -- Do not nest our callbacks if the game shares an editor.
        for _, old in pairs(records) do if old.entry == entry then return end end
        local r = {which = which, row = row, entry = entry, api = api, original = original, native = {}, widgets = {}}
        local initial = native_state(r)
        if not initial or initial == "none" then return end
        local images = {}
        for _, field in pairs({"imcheck", "imcheckinactive"}) do
            local shared
            for i = 1, 5 do
                local v = get(function() return r.native[i][field] end)
                if type(v) ~= "string" or v == "" or (shared and v ~= shared) then return end
                shared = v
            end
            images[field] = shared
        end
        for i = 1, #channels do
            local w = get(function()
                return api.stationtoggle({title = channels[i].title, active = "YES", value = "OFF",
                    imcheck = images.imcheck, imcheckinactive = images.imcheckinactive})
            end)
            if not w then destroy_unattached(api, r.widgets); return end
            r.widgets[i] = w
            for field, desired in pairs(images) do
                if get(function() return w[field] end) ~= desired then call(function() w[field] = desired end) end
                if get(function() return w[field] end) ~= desired then
                    destroy_unattached(api, r.widgets); return
                end
            end
            if get(function() return api.GetType(w) end) ~= "toggle"
                or toggle(get(function() return w.active end)) ~= true
                or toggle(get(function() return w.value end)) ~= false then
                destroy_unattached(api, r.widgets); return
            end
        end
        r.wrapper = function(self, ...) return action(r, self, ...) end
        call(function() entry.action = r.wrapper end)
        if get(function() return entry.action end) ~= r.wrapper then
            destroy_unattached(api, r.widgets); return
        end
        records[which] = r
        for i = 1, #r.widgets do
            local w = r.widgets[i]
            local ok, parent = call(api.Append, row, w)
            if not ok or (parent ~= row and get(function() return row[5+i] end) ~= w) then
                r.broken = true
                report_error("Skynet chat setup incomplete; restart VO before using custom channels")
                return
            end
            r.attached = i
            local mapped = call(api.Map, w)
            if not mapped then
                r.broken = true
                report_error("Skynet chat mapping failed; restart VO")
                return
            end
        end
        if not call(api.Refresh, row) or native_state(r) ~= initial or selection(r) ~= "native" then
            r.broken = true
            report_error("Skynet chat setup changed unexpectedly; restart VO")
            return
        end
        report("Skynet chat ready: " .. which)
    end

    -- Another plugin or the game may replace a callback. Never
    -- overwrite that replacement. Disable our selectors if detected,
    -- and lock the recognized entry if a custom draft could be exposed.
    local function quarantine(r)
        if r.quarantined then return end
        r.quarantined, r.broken = true, true
        local protect = selection(r) ~= "native" or r.draft or r.clear
        cancel_clear(r)
        for i = 1, #r.widgets do
            call(function() r.widgets[i].active = "NO" end)
        end
        if protect then
            call(function() r.entry.active = "NO" end)
            if toggle(get(function() return r.entry.active end)) ~= false then
                report_error("Native chat callback changed and chat lock could not be confirmed; do not type here")
            end
        end
        report_error("Native chat callback changed; Skynet selectors disabled; restart VO")
    end

    local function refresh()
        if not running or not in_game() then return end
        local which, row, radio, entry = active_screen()
        if not which then return end
        local old = records[which]
        if old then
            if current(old) then
                if get(function() return old.entry.action end) ~= old.wrapper then
                    quarantine(old)
                end
                return
            end
            -- A rebuilt screen is a new set of controls. Do not touch
            -- obsolete handles. Never attach again to the same editor.
            if old.entry == entry then return end
            cancel_clear(old)
            records[which] = nil
        end
        local api = capabilities()
        if api then install(which, row, radio, entry, api) end
    end

    local function arm_poll()
        if not running or poll then return end
        local timer = get(function() return Timer() end)
        if not timer then running = false; return end
        poll = timer
        if not call(function()
            return timer:SetTimeout(500, function()
                if poll ~= timer then return end
                poll = nil
                if running and in_game() then
                    refresh()
                    arm_poll()
                end
            end)
        end) then poll = nil; running = false; kill(timer) end
    end

    local function safe_remove(r)
        if r.draft and current(r) and get(function() return r.entry.value end) == "" then r.draft = nil end
        if r.broken or not current(r) or selection(r) ~= "native" or r.draft
            or get(function() return r.entry.action end) ~= r.wrapper then return false end
        for i = #r.widgets, 1, -1 do
            if not call(r.api.Detach, r.widgets[i]) or not call(r.api.Destroy, r.widgets[i]) then
                r.broken = true
                return false
            end
        end
        if not call(r.api.Refresh, r.row) or not call(function() r.entry.action = r.original end)
            or get(function() return r.entry.action end) ~= r.original then
            r.broken = true
            return false
        end
        return true
    end

    function adapter.Resume()
        if wanted and in_game() and not running and capabilities() then
            running = true
            -- Install after the current game/console callback has returned.
            arm_poll()
        end
    end

    -- A draft is tied to its original login. Never carry it into a
    -- later character/alliance; the player must empty the field first.
    function adapter.AccountEnded()
        for _, r in pairs(records) do
            if r.draft then r.stale = true end
            cancel_clear(r)
        end
    end

    function adapter.StopGame()
        running = false
        adapter.AccountEnded()
        local timer = poll
        poll = nil
        kill(timer)
        timer = opener
        opener = nil
        kill(timer)
        for which, r in pairs(records) do
            if safe_remove(r) then records[which] = nil end
        end
        -- When removal is unsafe the old callback remains fail-closed.
        -- The game may destroy those widgets on logout/interface unload.
    end

    function adapter.Enable()
        if not capabilities() then return nil, "Native chat controls unavailable" end
        if not in_game() then return nil, "Enter the game first" end
        wanted = true
        adapter.Resume()
        if not running then return nil, "Native chat timer unavailable" end
        return true
    end

    function adapter.Disable()
        wanted = false
        adapter.StopGame()
        for _ in pairs(records) do
            return nil, "Custom chat stopped; clear any Skynet draft, select a native channel on each screen and try again; restart if needed"
        end
        return true
    end

    function adapter.Status()
        local count = 0
        for _ in pairs(records) do count = count + 1 end
        return (running and "on" or "off") .. ", " .. count .. " screen(s) attached"
    end

    local function flight_editor()
        local hud = get(function() return HUD.chatcontainer.chatentry end)
        return hud and general_entry() == hud
    end

    local function open(channel, args)
        if args and args[1] then report_error("Use /" .. channel.opener .. " without arguments"); return end
        if not in_game() then report_error("Enter the game first"); return end
        if not channel.registered then report_error("Native chat prompt unavailable"); return end
        if not flight_editor() then
            report_error("Select " .. channel.title .. " in station or Navigation chat, or use /skynet chat " .. channel.id)
            return
        end
        if opener then return end
        local timer = get(function() return Timer() end)
        if not timer then report_error("Native chat prompt unavailable"); return end
        opener = timer
        if not call(function()
            return timer:SetTimeout(120, function()
                if opener ~= timer then return end
                opener = nil
                if in_game() and flight_editor() then
                    if not call(function() return ProcessEvent("ACTIVATE_CHAT_USER", channel.token .. " ") end) then
                        report_error("Native chat prompt unavailable")
                    end
                end
            end)
        end) then opener = nil; report_error("Native chat prompt unavailable") end
    end

    for i = 1, #channels do
        local channel = channels[i]
        channel.registered = call(function()
            return RegisterUserCommand(channel.token, function(_, args)
                if not in_game() or type(args) ~= "table" or not args[1] then return end
                for j = 1, #args do if type(args[j]) ~= "string" then return end end
                local text = table.concat(args, " ")
                if string.match(text, "^%s*/") then
                    report_error("Use the game console for slash commands")
                    return
                end
                local ok, id, err = pcall(send, channel.id, text)
                if not ok or not id then
                    report_error("Chat not sent: " .. (ok and tostring(err or "request rejected") or "request failed"))
                end
            end)
        end)
        call(function() return RegisterUserCommand(channel.opener, function(_, args) open(channel, args) end) end)
    end

    return adapter
end
