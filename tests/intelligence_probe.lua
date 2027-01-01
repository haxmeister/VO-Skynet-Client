-- A manual read-only survey of possible HUD and navigation anchors.
-- No UI objects, native callbacks, notes or Skynet requests are changed.
return function(emit)
    local function get(fn)
        local ok, result = pcall(fn)
        if ok then return result end
    end
    local function line(text) emit("Intelligence probe: " .. text) end
    local function named(name, read)
        local value = get(read)
        line(name .. " = " .. type(value))
        return value
    end
    local hud = named("HUD", function() return HUD end)
    local navigation = named("PDAShipNavigationTab", function() return PDAShipNavigationTab end)
    local ship = named("PDAShipTab", function() return PDAShipTab end)
    local pda = named("PDAChatArea", function() return PDAChatArea end)
    local station = named("StationChatArea", function() return StationChatArea end)
    named("CreateNavigationPDATab", function() return CreateNavigationPDATab end)
    named("CreateShipPDATab", function() return CreateShipPDATab end)
    local notes = named("SystemNotes", function() return SystemNotes end)
    local api = named("iup", function() return iup end)

    -- Record keys and types, not player names, note contents or chat text.
    if type(notes) == "table" then
        local summary = get(function()
            local count, first = 0, {}
            for key, value in pairs(notes) do
                count = count + 1
                if count > 64 then return "64+ entries" end
                local shape = type(key) .. " -> " .. type(value)
                first[shape] = true
            end
            local shapes = {}
            for shape in pairs(first) do shapes[#shapes+1] = shape end
            table.sort(shapes)
            return tostring(count) .. " entries (" .. table.concat(shapes, ", ") .. ")"
        end)
        line("SystemNotes: " .. (summary or "cannot enumerate"))
    end
    if type(hud) == "table" then
        local fields = get(function()
            local names, count = {}, 0
            for key, value in pairs(hud) do
                count = count + 1
                if count > 128 then break end
                if type(key) == "string" and #key <= 64 and key:match("^[%a_][%w_]*$") then
                    names[#names+1] = key .. ":" .. type(value)
                end
            end
            table.sort(names)
            if count > 128 then names[#names+1] = "(truncated)" end
            return names
        end)
        if fields then
            -- Group output to keep the number of log lines small.
            for i = 1, #fields, 5 do
                line("HUD fields: " .. table.concat(fields, ", ", i, math.min(i+4, #fields)))
            end
        end
    end

    if type(api) ~= "table" or type(get(function() return api.GetType end)) ~= "function"
        or type(get(function() return api.GetParent end)) ~= "function" then
        line("IUP tree inspection unavailable")
        return
    end
    local function kind(w)
        if type(w) ~= "userdata" then return end
        local v = get(function() return api.GetType(w) end)
        if type(v) == "string" and #v <= 40 and v:match("^[%w_]+$") then return v end
    end
    local function parent(w)
        local p = get(function() return api.GetParent(w) end)
        if kind(p) then return p end
    end
    local function describe(w)
        local class = kind(w)
        if not class then return end
        local state = get(function() return w.visible end)
        local title = get(function() return w.title end)
        -- A short whitelist of navigation captions is enough to identify
        -- view switches without ever logging arbitrary text fields.
        local captions = {Navigation=true, Nav=true, System=true, Universe=true,
            Sector=true, ["System Map"]=true, ["Universe Map"]=true, ["Sector Map"]=true, Notes=true}
        return class .. (state == "YES" and " visible" or state == "NO" and " hidden" or "")
            .. (type(title) == "string" and captions[title] and (" title=" .. title) or "")
    end
    local function ancestry(name, w)
        local path = {}
        for _ = 1, 6 do
            local info = describe(w)
            if not info then break end
            path[#path+1] = info
            local p = parent(w)
            if p == w then break end
            w = p
        end
        if #path > 0 then line(name .. ": " .. table.concat(path, " <- ")) end
    end
    ancestry("HUD.targetname", get(function() return hud.targetname end))
    ancestry("HUD.chatcontainer", get(function() return hud.chatcontainer end))
    ancestry("PDAChatArea", pda)
    ancestry("StationChatArea", station)
    ancestry("PDAShipTab", ship)
    ancestry("PDAShipNavigationTab", navigation)

    -- Traverse only the current navigation anchor or the PDA chat's
    -- nearby parent as a fallback. Parent checks reject unrelated handles.
    local root = navigation
    if not kind(root) then root = ship end
    if not kind(root) and kind(pda) then root = parent(pda) end
    if not kind(root) then line("No navigation anchor found"); return end
    local count, seen = 0, {}
    local function walk(w, path, depth)
        if count >= 48 or seen[w] then return end
        local info = describe(w)
        if not info then return end
        count, seen[w] = count+1, true
        line(path .. " " .. info)
        if depth >= 4 or w == pda or w == station then return end
        for i = 1, 16 do
            if count >= 48 then break end
            local child = get(function() return w[i] end)
            if not kind(child) then break end
            if parent(child) == w then walk(child, path .. "." .. tostring(i), depth+1) end
        end
    end
    walk(root, "nav", 0)
    line("Navigation nodes: " .. tostring(count) .. " (limit 48, depth 4)")
end
