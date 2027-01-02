-- Core with optional native chat adapter. Automatic connection is opt-in.
local json_ok, json = pcall(function()
    local decoder = dofile("JSON/lunajson/decoder.lua")
    local encoder = dofile("JSON/lunajson/encoder.lua")
    local adapter = dofile("JSON/lunajson/adapter.lua")
    return adapter(decoder, encoder)
end)
local tcp_ok, tcp = pcall(dofile, "TCP/client.lua")
local probe_ok, probe = pcall(dofile, "tests/json_probe.lua")

-- VO resolves plugin-relative files during initialization. Retain all
-- module handles here instead of loading files in later game callbacks.
local frame_ok, framer = pcall(dofile, "Skynet/u32be.lua")
local frame_probe_ok, frame_probe = pcall(dofile, "tests/frame_probe.lua")
local transport_ok, transport = pcall(function()
    if not tcp_ok or not json_ok or not frame_ok then
        error("dependency load failed")
    end
    return dofile("Skynet/transport.lua")(tcp, json, framer)
end)

local output = dofile("Skynet/output.lua")(print)
local report, report_error = output.info, output.error
local appearance = dofile("Skynet/appearance.lua")
local function report_character(before, name, vo_id, after)
    output.character(before, name, appearance.GetCharacter(vo_id), after)
end
local function remote_appearance(info)
    -- Remote records contain a faction ID rather than a presentation
    -- code. Use the native palette if no local color was supplied.
    if type(info) == "table" and not info.faction_color then
        local decorated = appearance.GetFaction(info.faction_id) or {}
        decorated.guild_tag = info.guild_tag
        info = decorated
    end
    return info
end
local function report_remote_character(before, name, info, after)
    output.character(before, name, remote_appearance(info), after)
end
local function report_probe(message)
    if string.match(message, "^FAIL ") or string.match(message, "^WARN ")
        or string.match(message, "[1-9]%d* failed")
        or string.match(message, "[1-9]%d* warnings") then
        report_error(message)
    else
        report(message)
    end
end

local function run_probe()
    report("Lua runtime: " .. tostring(_VERSION))
    report("TCPSocket: " .. type(TCPSocket))
    if tcp_ok and type(tcp) == "table" and type(tcp.Connect) == "function" then
        report("Bundled TCP loads: PASS")
    else
        report_error("Bundled TCP loads: FAIL (" .. tostring(tcp) .. ")")
    end
    if not json_ok or type(json) ~= "table" then
        report_error("Lunajson load: FAIL (" .. tostring(json) .. ")")
        return
    end
    if not probe_ok or type(probe) ~= "table" then
        report_error("JSON probe load: FAIL (" .. tostring(probe) .. ")")
        return
    end
    report("Lunajson load: PASS")
    local ok, result = pcall(probe.run, json, report_probe)
    if not ok then report_error("JSON probe failed: " .. tostring(result)) end
end

local function run_frame_probe()
    if not frame_ok then
        report_error("U32BE load: FAIL (" .. tostring(framer) .. ")")
        return
    end
    if not frame_probe_ok then
        report_error("Framing probe load: FAIL (" .. tostring(frame_probe) .. ")")
        return
    end
    local ok, err = pcall(frame_probe.run, framer, report_probe)
    if not ok then report_error("Framing probe failed: " .. tostring(err)) end
end


-- Store the core's preferences separately from optional UI plugins.
-- Keep native calls inside functions so an unavailable gkini API cannot
-- break module loading under VO's strict global sandbox.
local settings, settings_warning, auto_warning, account_warning = dofile("Skynet/settings.lua")(
    function(section, key, default) return gkini.ReadString(section, key, default) end,
    function(section, key, value) return gkini.WriteString(section, key, value) end)
if settings_warning then report_error(settings_warning) end
if auto_warning then report_error(auto_warning) end
if account_warning then report_error(account_warning) end

-- A persistent development session. Saved login is opt-in; no retry loop.
-- All modules are loaded during initialization.
local session, maybe_auto_login, target_notice, native_chat, native_charinfo, refresh_presence, sighting_observer
local login_attempted, presence_hud, sightings_hud
local asteroid_scan, last_scan, scan_transition
local in_game, auto_attempted, unloading, initialized = false, false, false, false

-- These preferences control the native chat window, not delivery to UI
-- plugins. Wait for the current login's settings rather than guessing
-- or displaying messages with an old character's preferences.
local function display_chat(data)
    if not session then return end
    local remote = session.GetRemoteSettings()
    if remote.state ~= "ready" or remote.connection_id ~= data.connection_id then return end
    local message = data.message
    if type(message) ~= "table" or type(message.sender) ~= "table"
        or type(message.sender.name) ~= "string" or message.sender.name == ""
        or type(message.text) ~= "string" or message.text == "" then return end
    if not ((message.channel == "public" and remote.account.show_public_chat)
        or (message.channel == "alliance" and remote.account.show_alliance_chat)) then return end
    -- Use only validated portable fields, not an arbitrary wire color.
    local info = remote_appearance(appearance.CopyFields(message.sender, {}))
    output.chat(message.channel, message.sender.name, info, message.text)
end

local function valid_sector(sector)
    return type(sector) == "number" and sector >= 1 and sector <= 2147483647
        and sector == math.floor(sector)
end

local function display_presence(reply, live)
    local rows = reply.characters
    local count = type(rows) == "table" and (live and #rows or rows[0])
    if type(rows) ~= "table" or rows == json.null or type(count) ~= "number" then
        report_error("Invalid presence list")
        return
    end
    -- Check every row before printing any part of the roster.
    for i = 1, count do
        local row = rows[i]
        if type(row) ~= "table" or type(row.name) ~= "string" or row.name == ""
            or (row.sector ~= json.null and not (live and row.sector == nil) and not valid_sector(row.sector)) then
            report_error("Invalid presence list")
            return
        end
    end
    if count == 0 then report("No alliance characters online"); return end
    report("Alliance presence (" .. count .. " online" .. (live and ", live" or "") .. "):")
    for i = 1, count do
        local row = rows[i]
        local location = "Unknown sector"
        if row.sector ~= nil and row.sector ~= json.null then
            location = type(row.sector_name) == "string" and row.sector_name ~= ""
                and row.sector_name or "Sector " .. tostring(row.sector)
        end
        report_remote_character("", row.name, appearance.CopyFields(row, {}), ": " .. location)
    end
end

local function emit(name, data)
    if name == "SKYNET_CLIENT_STATE" then
        if data.state == "connecting" then
            report("Connecting to " .. data.host .. ":" .. data.port)
        elseif data.state == "connected" then
            report("Connected")
        elseif data.failed then
            report_error("Disconnected: " .. tostring(data.reason))
        else
            report("Disconnected: " .. tostring(data.reason))
        end
    elseif name == "SKYNET_CLIENT_ACCOUNT" then
        if data.reason == "login rejected" then
            report_error("Login failed. Check your game credentials.")
        elseif data.reason == "legacy character unlinked" then
            report_error("Ask a Skynet administrator to link your original character. Use /skynet account character.")
        elseif data.reason == "VO character owned" then
            report_error("This VO character ID belongs to another Skynet account. Contact an administrator.")
        elseif data.reason == "character retired" then
            report_error("This Skynet character was previously retired. Ask an administrator to remove the old record.")
        elseif data.reason == "logout rejected" then
            report_error("Account logout failed")
        elseif data.reason == "logout complete" then
            report("Logged out of Skynet")
        elseif data.state == "logging_in" then
            report("Logging in to Skynet")
        elseif data.state == "logging_out" then
            report("Logging out of Skynet")
        elseif data.state == "logged_in" and not data.reason then
            report_character("Logged in as ", data.character.name, data.character.vo_character_id)
        end
    elseif name == "SKYNET_CLIENT_REMOTE_SETTINGS" and data.state == "error" then
        report_error("Settings refresh failed: " .. tostring(data.reason))
    elseif name == "SKYNET_CLIENT_REQUEST_RESULT" and
        (data.action == "standing.set" or data.action == "standing.remove"
            or data.action == "warranty.grant" or data.action == "warranty.revoke") then
        local reply = data.message
        if data.received and reply and (reply.ok == 1 or reply.ok == true) then
            if data.action == "standing.set" then report("Standing saved")
            elseif data.action == "standing.remove" then report("Standing removed")
            elseif data.action == "warranty.grant" then report("Warranty granted or extended")
            else report("Warranty revoked") end
        elseif data.received then
            report_error("Standing or warranty request rejected: " .. tostring(reply and reply.error or "invalid reply"))
        elseif data.action == "warranty.grant" then
            report_error("Warranty result not received; check protection before retrying")
        else
            report_error("Standing or warranty result not received: " .. tostring(data.reason))
        end
    elseif name == "SKYNET_CLIENT_ASTEROID_SCAN_ERROR" then
        report_error("Asteroid scan not sent: " .. tostring(data.reason))
    elseif name == "SKYNET_CLIENT_REQUEST_RESULT" and data.action == "asteroid.scan" then
        local reply = data.message
        if data.received and reply and (reply.ok == 1 or reply.ok == true) then
            report("Asteroid scan saved (" .. reply.scope .. "): sector "
                .. tostring(reply.sector) .. ", object " .. tostring(reply.object_id))
        elseif data.received then
            report_error("Asteroid scan rejected: " .. tostring(reply and reply.error or "invalid reply"))
        else
            report_error("Asteroid scan not confirmed: " .. tostring(data.reason))
        end
    elseif name == "SKYNET_CLIENT_SIGHTING_ERROR" then
        report_error("Sighting report failed: " .. tostring(data.reason))
    elseif name == "SKYNET_CLIENT_PRESENCE_ERROR" then
        report_error("Presence update not sent: " .. tostring(data.reason))
    elseif name == "SKYNET_CLIENT_REQUEST_RESULT" and data.presence_current
        and (data.action == "presence.list" or data.action == "presence.update") then
        local reply = data.message
        if data.received and reply and (reply.ok == 1 or reply.ok == true) then
            if data.action == "presence.list" then display_presence(reply) end
        else
            report_error("Presence " .. (data.action == "presence.list" and "list" or "update")
                .. " failed: " .. tostring(reply and reply.error or data.reason or "invalid reply"))
        end
    elseif name == "SKYNET_CLIENT_REQUEST_RESULT" and data.action == "chat.send" then
        local reply = data.message
        if data.received then
            if not reply or (reply.ok ~= 1 and reply.ok ~= true) then
                report_error("Chat rejected: " .. tostring(reply and reply.error or "invalid reply"))
            end
        else
            report_error("Chat delivery not confirmed; check before retrying")
        end
    elseif name == "SKYNET_CLIENT_REQUEST_RESULT" and data.action == "system.ping" then
        if data.received then
            report("system.pong received: PASS")
        else
            report_error("Ping failed: " .. tostring(data.reason))
        end
    end
    if name == "SKYNET_CLIENT_MESSAGE" and data.action == "chat.message" then
        -- A display failure must not prevent the event from reaching UI plugins.
        pcall(display_chat, data)
    end
    if native_chat and name == "SKYNET_CLIENT_ACCOUNT"
        and (data.state == "logging_out" or data.state == "logged_out") then
        pcall(native_chat.AccountEnded)
    end
    if target_notice and ((name == "SKYNET_CLIENT_STATE" and data.state == "disconnected")
        or (name == "SKYNET_CLIENT_ACCOUNT" and (data.state == "logging_out" or data.state == "logged_out"))) then
        target_notice.Reset()
    end
    if native_charinfo and ((name == "SKYNET_CLIENT_STATE" and data.state == "disconnected")
        or (name == "SKYNET_CLIENT_ACCOUNT" and (data.state == "logging_out" or data.state == "logged_out"))) then
        pcall(native_charinfo.Reset)
    end
    if presence_hud and (name == "SKYNET_CLIENT_PRESENCE"
        or name == "SKYNET_CLIENT_ACCOUNT"
        or (name == "SKYNET_CLIENT_STATE" and data.state == "disconnected")) then
        local updated = pcall(presence_hud.StateChanged)
        if not updated then report_error("Native presence HUD update failed") end
    end
    if sightings_hud and (name == "SKYNET_CLIENT_SIGHTINGS"
        or name == "SKYNET_CLIENT_SIGHTING_ACCESS" or name == "SKYNET_CLIENT_STANDINGS"
        or name == "SKYNET_CLIENT_PRESENCE"
        or name == "SKYNET_CLIENT_ACCOUNT"
        or (name == "SKYNET_CLIENT_STATE" and data.state == "disconnected")) then
        local updated = pcall(sightings_hud.StateChanged)
        if not updated then report_error("Native sightings HUD update failed") end
    end
    local connected = name == "SKYNET_CLIENT_STATE" and data.state == "connected"
    local ok = pcall(function() ProcessEvent(name, data) end)
    if not ok then report_error("Could not dispatch " .. name) end
    if sighting_observer then
        if name == "SKYNET_CLIENT_SIGHTING_ACCESS" then
            sighting_observer.Reset()
            if data.can_report then sighting_observer.Schedule() end
        elseif (name == "SKYNET_CLIENT_ACCOUNT" and data.state ~= "logged_in")
            or (name == "SKYNET_CLIENT_STATE" and data.state == "disconnected") then
            sighting_observer.Reset()
        end
    end
    if connected and maybe_auto_login then maybe_auto_login() end
    if refresh_presence and name == "SKYNET_CLIENT_ACCOUNT" and data.state == "logged_in" then
        refresh_presence()
    end
    if target_notice and (name == "SKYNET_CLIENT_REMOTE_SETTINGS" or name == "SKYNET_CLIENT_STANDINGS") then
        target_notice.StateChanged()
    end
    if native_charinfo and (name == "SKYNET_CLIENT_REMOTE_SETTINGS" or name == "SKYNET_CLIENT_STANDINGS") then
        pcall(native_charinfo.StateChanged)
    elseif native_charinfo and name == "SKYNET_CLIENT_REQUEST_RESULT" then
        pcall(native_charinfo.RequestResult,data)
    end
end

if transport_ok then
    local ok, result = pcall(function()
        local new_standings = dofile("Skynet/standings.lua")
        local new_presence = dofile("Skynet/presence.lua")
        local new_sightings = dofile("Skynet/sightings.lua")
        asteroid_scan = dofile("Skynet/asteroid_scan.lua")
        return dofile("Skynet/session.lua")(transport, function() return Timer() end, emit, settings,
            new_standings, json.null, function() return gkmisc.GetGameTime() end, appearance.CopyFields, new_presence, new_sightings, function()
                if unloading or not in_game then return end
                local connected = IsConnected()
                if connected == true or connected == 1 then return GetCharacterID() end
            end)
    end)
    if ok then session = result else report_error("Session load failed: " .. tostring(result)) end
else
    report_error("Transport load failed: " .. tostring(transport))
end

-- The login event is authoritative. This guarded query also handles
-- an interface reload while a character is already in the game.
local function already_in_game()
    local ok, result = pcall(function()
        local connected = IsConnected()
        if connected ~= true and connected ~= 1 then return false end
        local character = GetCharacterID()
        return type(character) == "number" and character > 0
    end)
    return ok and result == true
end

-- A login reply may arrive after VO has changed characters. Confirm
-- the game identity before reporting any location, including event values.
refresh_presence = function(event_sector, changing)
    if unloading or not session then return end
    local account = session.GetAccount()
    if account.state ~= "logged_in" then return end
    local ok, same = pcall(function()
        local connected = IsConnected()
        return (connected == true or connected == 1)
            and GetCharacterID() == account.character.vo_character_id
    end)
    if not ok or not same then return end
    local sector = event_sector
    if not valid_sector(sector) then
        -- Also handles the first login before VO has a sector and games
        -- where a sector event arrives without a usable argument.
        local read, value = pcall(function() return GetCurrentSectorid() end)
        if not read then return end
        sector = value
    end
    if not valid_sector(sector) then sector = nil end
    local alignment
    if sector and not changing then
        -- SECTOR_CHANGED may precede the new sector's alignment data.
        -- Read the current alignment at login or SECTOR_LOADED instead.
        local read, faction = pcall(function() return tonumber((GetSectorAlignment())) end)
        if read and valid_sector(faction) then alignment = faction end
    end
    local sent, err = session.UpdatePresence(sector, alignment)
    if not sent then report_error("Presence update not sent: " .. tostring(err)) end
end

local function maybe_auto_connect()
    if not session or not initialized or unloading or not in_game or auto_attempted
        or not settings.CanAutoConnect() then return end
    auto_attempted = true
    if session.Status().state ~= "disconnected" then return end
    local ok, err = session.Connect()
    if not ok then report_error("Automatic connection failed: " .. tostring(err)) end
end

local function set_auto_connect(enabled)
    local was_enabled = settings.GetAutoConnect()
    local ok, err = session.SetAutoConnect(enabled)
    if not ok then return nil, err end
    if enabled and not was_enabled then
        auto_attempted = false
        if not in_game then in_game = already_in_game() end
        maybe_auto_connect()
    end
    return true
end

local function ready()
    if not session then
        report_error("Core not available. Run /skynet test json and /skynet test framing.")
        return false
    end
    return true
end

local function connect()
    if not ready() then return end
    local ok, err = session.Connect()
    if not ok then report_error(err) end
end
local function disconnect()
    if not ready() then return end
    local ok, err = session.Disconnect()
    if not ok then report_error(err) end
end
local function status_command()
    if not ready() then return end
    local status = session.Status()
    report(status.state .. " (" .. status.host .. ":" .. status.port
        .. "), pending requests: " .. status.pending)
end
local function ping()
    if not ready() then return end
    local id, err = session.Request({action = "system.ping"}, "system.pong")
    if not id then report_error("Ping failed: " .. tostring(err)) end
end

-- Obtain the display name and permanent character ID only from VO.
local function current_character()
    if not already_in_game() then return nil, "Enter the game before logging in to Skynet" end
    local ok, name, id = pcall(function()
        local before = GetCharacterID()
        local current_name = GetPlayerName()
        if before ~= GetCharacterID() then return nil end
        return current_name, before
    end)
    if not ok or type(name) ~= "string" or name == "" or type(id) ~= "number"
        or not (id >= 1 and id <= 999999999999999 and id == math.floor(id)) then
        return nil, "Current game character unavailable"
    end
    return name, id
end

-- Local experiment: compare two VO lookups before relying on a target ID
-- for standings. This does not use the Skynet connection or store data.
local function inspect_target(verbose, quiet)
    local target_error = quiet and function() end or report_error
    if not already_in_game() then
        target_error("Enter the game before testing a target")
        return
    end
    local ok, name = pcall(function() return GetTargetInfo() end)
    if not ok then target_error("GetTargetInfo unavailable"); return end
    if type(name) ~= "string" or name == "" then
        target_error("Select another player as your target")
        return
    end
    if string.sub(name, 1, 1) == "*" then
        target_error("NPC targets are not player characters")
        return
    end
    local function valid_id(id)
        return type(id) == "number" and id >= 1 and id <= 999999999999999
            and id == math.floor(id)
    end
    local lookup_ok, lookup_id = pcall(function() return GetCharacterIDByName(name) end)
    local name_ok, lookup_name
    if lookup_ok and valid_id(lookup_id) then
        name_ok, lookup_name = pcall(function() return GetPlayerName(lookup_id) end)
    end
    local radar_id, ambiguous
    local radar_ok = pcall(function()
        ForEachPlayer(function(id)
            if valid_id(id) and GetPlayerName(id) == name then
                if radar_id and radar_id ~= id then ambiguous = true end
                radar_id = id
            end
        end)
    end)
    local still_ok, still_name = pcall(function() return GetTargetInfo() end)
    if not still_ok or still_name ~= name then
        target_error("Target changed or became unavailable; try again")
        return
    end
    if verbose then
        report("Target: " .. name)
        if lookup_ok and valid_id(lookup_id) then
            report("GetCharacterIDByName: " .. string.format("%.0f", lookup_id))
            if name_ok and lookup_name == name then
                report("GetPlayerName: " .. lookup_name)
            else
                target_error("GetPlayerName: target name not confirmed")
            end
        else
            target_error("GetCharacterIDByName: no valid ID")
        end
        if not radar_ok then
            target_error("ForEachPlayer: unavailable")
        elseif ambiguous then
            target_error("ForEachPlayer: ambiguous target name")
        elseif radar_id then
            report("ForEachPlayer: " .. string.format("%.0f", radar_id))
        else
            target_error("ForEachPlayer: target not found")
        end
    end -- verbose diagnostic
    if lookup_ok and name_ok and lookup_name == name and radar_ok
        and not ambiguous and radar_id == lookup_id then
        if verbose then report("Target ID agreement: PASS") end
        return name, lookup_id
    end
    target_error(verbose and "Target ID agreement: NOT CONFIRMED" or "Target ID could not be confirmed; try again")
end

local function run_target_probe()
    inspect_target(true)
end

-- Capture the actual three player-nation colors for the future web
-- palette. This explicit diagnostic is never printed during gameplay.
local function run_faction_probe()
    for id = 1, 3 do
        local info = appearance.GetFaction(id)
        report("Faction " .. id .. " (" .. (info.faction_name or "unknown") .. "): "
            .. (info.faction_color or "unavailable"))
    end
    local name, id = current_character()
    if not name then report_error(id); return end
    local info = appearance.GetCharacter(id)
    report("Current character faction: " .. tostring(info.faction_id or "unknown"))
    report_character("Current character: ", name, id)
    if session then
        local account = session.GetAccount()
        if account.state == "logged_in" and account.character.vo_character_id == id then
            local stored = account.character
            report("Skynet saved faction: " .. tostring(stored.faction_id or "unknown"))
            report("Skynet saved guild: " .. (stored.guild_tag == nil and "unknown"
                or stored.guild_tag == "" and "(none)" or stored.guild_tag))
        else
            report("Skynet appearance: log in first")
        end
    end
end

local function login(username, password)
    local status = session.Status()
    if status.state ~= "connected" then return nil, "not connected" end
    if username == nil and password == nil then
        username, password = settings.GetSavedCredentials()
        if not username then return nil, password end
    end
    local name, vo_id = current_character()
    if not name then return nil, vo_id end
    -- An explicit login also counts as an attempt on this connection.
    login_attempted = status.connection_id
    return session.Login(username, password, name, vo_id, appearance.GetCharacter(vo_id))
end

maybe_auto_login = function()
    if not session or not initialized or unloading or not in_game
        or not settings.CanAutoLogin() then return end
    local status = session.Status()
    if status.state ~= "connected" or status.account_state ~= "logged_out"
        or login_attempted == status.connection_id then return end
    -- The VO character may not be ready immediately on entering the game.
    -- Wait for a later game event; never retry an authentication request.
    local name, vo_id = current_character()
    if not name then return end
    local username, password = settings.GetSavedCredentials()
    if not username then return end
    login_attempted = status.connection_id
    local id, err = session.Login(username, password, name, vo_id, appearance.GetCharacter(vo_id))
    if not id then report_error("Automatic login failed: " .. tostring(err)) end
end

local function set_auto_login(enabled)
    local was_enabled = settings.CanAutoLogin()
    local ok, err = session.SetAutoLogin(enabled)
    if not ok then return nil, err end
    if enabled and not was_enabled then
        if not in_game then in_game = already_in_game() end
        maybe_auto_login()
    end
    return true
end

local function show_account_preferences()
    local preferences = session.GetAccountSettings()
    if preferences.matches_server then
        report("Saved game username: " .. preferences.username)
    elseif preferences.saved then
        report("Saved game credentials are for another server")
    else
        report("No saved game credentials")
    end
    report("Automatic login: " .. (preferences.auto_login and "on" or "off"))
end

local function account_command(args)
    if not ready() then return end
    local action = args[2] and string.lower(args[2]) or "status"
    if action == "status" and not args[3] then
        local account = session.GetAccount()
        if account.state == "logged_in" then
            report_character("Account: " .. account.player.username .. " (", account.character.name,
                account.character.vo_character_id, ")")
        elseif account.state == "logging_in" then
            report("Account: Logging in")
        elseif account.state == "logging_out" then
            report("Account: Logging out")
        else
            report("Account: Logged out")
        end
        show_account_preferences()
        return
    end
    if action == "character" and not args[3] then
        local name, vo_id = current_character()
        if not name then report_error(vo_id); return end
        report_character("Current VO character: ", name, vo_id, " (VO ID " .. string.format("%.0f", vo_id) .. ")")
        return
    end
    local id, err
    if action == "set" and args[3] and args[4] then
        id, err = session.SetCredentials(args[3], table.concat(args, " ", 4))
        if id then report("Saved game credentials for this server") end
    elseif action == "clear" and not args[3] then
        id, err = session.ClearCredentials()
        if id then report("Saved game credentials cleared") end
    elseif action == "auto" then
        local mode = args[3] and string.lower(args[3])
        if not mode then show_account_preferences(); return end
        if args[4] or (mode ~= "on" and mode ~= "off") then
            report_error("Usage: /skynet account auto [on | off]")
            return
        end
        id, err = set_auto_login(mode == "on")
        if id then show_account_preferences() end
    elseif action == "login" and not args[3] then
        id, err = login()
    elseif action == "login" and args[3] and args[4] then
        -- VO supplies words, not the original input string. Preserve single
        -- spaces between words; a UI can pass the exact password to Login.
        id, err = login(args[3], table.concat(args, " ", 4))
    elseif action == "logout" and not args[3] then
        id, err = session.Logout()
    else
        report_error("Usage: /skynet account [status | character | set <username> <password> | clear | auto [on | off] | login [<username> <password>] | logout]")
        return
    end
    if not id then report_error(err) end
end

local function remote_settings_command(args)
    if not ready() then return end
    local action = args[2] and string.lower(args[2]) or "status"
    if args[3] or (action ~= "status" and action ~= "refresh") then
        report_error("Usage: /skynet settings [status | refresh]")
        return
    end
    if action == "refresh" then
        local ok, err = session.RefreshRemoteSettings()
        if not ok then report_error(err); return end
        report("Settings refresh requested")
        return
    end
    local remote = session.GetRemoteSettings()
    if remote.state == "not_logged_in" then
        report("Remote settings: log in to Skynet first")
    elseif remote.state == "loading" then
        report("Remote settings: loading")
    elseif remote.state == "error" then
        report_error("Remote settings unavailable: " .. tostring(remote.reason))
    else
        report("Account settings:")
        report("Show public chat: " .. (remote.account.show_public_chat and "on" or "off"))
        report("Show alliance chat: " .. (remote.account.show_alliance_chat and "on" or "off"))
        report("Character settings:")
        report("Show target standing: " .. (remote.character.show_target_standing and "on" or "off"))
    end
end

-- Inspect and edit only the confirmed target's permanent VO ID. Reads
-- never send a request; mutations are confirmed by their server result.
local function read_target_standing()
    local name, id = inspect_target(false)
    if not name then return end
    local entry, err = session.GetStanding(id)
    if err then report_error(err); return end
    report_character("Target: ", name, id)
    if not entry then report("Standing: unknown"); return end
    if entry.effective_standing then
        report("Standing: " .. string.upper(entry.effective_standing))
    else
        report("Base standing: " .. string.upper(entry.standing or "unknown") .. " (effective status unavailable)")
    end
    if entry.note ~= "" then report("Note: " .. entry.note) end
    if entry.warranty_expires_at then
        if entry.warranty_remaining_seconds == nil then
            report("Warranty expiry: " .. string.format("%.0f", entry.warranty_expires_at)
                .. " (live time unavailable)")
        elseif entry.warranty_remaining_seconds > 0 then
            report("Warranty: approximately " .. string.format("%.0f", entry.warranty_remaining_seconds)
                .. " seconds remaining")
        else
            report("Warranty: expired")
        end
    end
end

local function target_write(action, fields)
    local status = session.Status()
    if status.account_state ~= "logged_in" then report_error("Log in to Skynet first"); return end
    if status.pending > 0 then report_error("Wait for the pending Skynet request before editing"); return end
    local name, id = inspect_target(false)
    if not name then return end
    fields.action, fields.vo_character_id = action, id
    if action == "standing.set" or action == "warranty.grant" then fields.name = name end
    local request, err = session.Request(fields, action .. "_result")
    if not request then report_error(err) end
end

local function standing_command(args)
    if not ready() then return end
    local action = args[2] and string.lower(args[2]) or "status"
    if action == "status" and not args[3] then
        local data = session.GetStandings()
        if data.state == "ready" then
            report("Standings cache: ready (" .. data.count .. " records, revision " .. data.revision .. ")")
        elseif data.reason then
            report("Standings cache: " .. data.state .. " (" .. data.reason .. ")")
        else
            report("Standings cache: " .. data.state)
        end
    elseif action == "refresh" and not args[3] then
        local ok, err = session.RefreshStandings()
        if not ok then report_error(err); return end
        report("Standings refresh requested")
    elseif action == "target" and not args[3] then
        read_target_standing()
    elseif action == "set" and args[3] then
        local standing = string.lower(args[3])
        if standing ~= "ally" and standing ~= "neutral" and standing ~= "kos" then
            report_error("Standing must be ally, neutral or kos"); return
        end
        local note = table.concat(args, " ", 4)
        target_write("standing.set", {standing = standing, note = note})
    elseif action == "remove" and not args[3] then
        target_write("standing.remove", {})
    else
        report_error("Usage: /skynet standing [status | refresh | target | set <ally | neutral | kos> [note] | remove]")
    end
end

local function warranty_command(args)
    if not ready() then return end
    local action = args[2] and string.lower(args[2])
    if action == "grant" and args[3] and not args[4] then
        local seconds = tonumber(args[3])
        if not string.match(args[3], "^[1-9]%d*$") or not seconds or seconds > 315360000 then
            report_error("Enter a warranty duration in seconds (1 to 315360000)"); return
        end
        target_write("warranty.grant", {duration_seconds = seconds})
    elseif action == "revoke" and not args[3] then
        target_write("warranty.revoke", {})
    else
        report_error("Usage: /skynet warranty [grant <seconds> | revoke]")
    end
end

local function show_server()
    local server = settings.GetServer()
    report("Server: " .. server.host .. ":" .. server.port)
end

local function show_auto_connect()
    report("Automatic connection: " .. (settings.GetAutoConnect() and "on" or "off"))
end

local function server_command(args)
    if not args[2] then
        show_server()
        return
    end
    local action = string.lower(args[2])
    local ok, err
    if action == "auto" then
        local mode = args[3] and string.lower(args[3])
        if not mode then show_auto_connect(); return end
        if args[4] or (mode ~= "on" and mode ~= "off") then
            report_error("Usage: /skynet server auto [on | off]")
            return
        end
        if not ready() then return end
        ok, err = set_auto_connect(mode == "on")
        if not ok then report_error(err); return end
        show_auto_connect()
        return
    elseif action == "set" and args[3] and args[4] and not args[5] then
        if not ready() then return end
        ok, err = session.SetServer(args[3], args[4])
    elseif action == "reset" and not args[3] then
        if not ready() then return end
        ok, err = session.ResetServer()
    else
        report_error("Usage: /skynet server [set <host> <port> | reset | auto [on | off]]")
        return
    end
    if not ok then report_error(err); return end
    local server = settings.GetServer()
    report("Saved server: " .. server.host .. ":" .. server.port)
end

local function chat_command(args)
    if not ready() then return end
    local channel = args[2] and string.lower(args[2])
    if channel == "native" then
        if not native_chat then report_error("Native chat adapter unavailable"); return end
        local option = args[3] and string.lower(args[3])
        if not option or option == "status" then
            report("Native selector integration: " .. native_chat.Status())
        elseif not args[4] and (option == "on" or option == "off") then
            local ok, err
            local called
            if option == "on" then called, ok, err = pcall(native_chat.Enable)
            else called, ok, err = pcall(native_chat.Disable) end
            if not called then report_error("Native chat setup or cleanup failed; restart VO")
            elseif ok then report("Native selector integration: " .. native_chat.Status())
            else report_error(err) end
        else report_error("Usage: /skynet chat native [on | off | status]") end
        return
    end
    if (channel == "public" or channel == "alliance") and args[3] then
        local id, err = session.SendChat(channel, table.concat(args, " ", 3))
        if not id then report_error("Chat not sent: " .. tostring(err)) end
    else
        report_error("Usage: /skynet chat public|alliance <message> or /skynet chat native [on|off|status]")
    end
end

local function presence_command(args)
    if not ready() then return end
    if args[2] then
        if string.lower(args[2]) == "hud" then
            if not presence_hud then report_error("Native presence HUD unavailable"); return end
            local option = args[3] and string.lower(args[3]) or "status"
            local methods = {on = presence_hud.Enable, off = presence_hud.Disable,
                toggle = presence_hud.Toggle}
            if args[4] or (option ~= "status" and not methods[option]) then
                report_error("Usage: /skynet presence hud [on | off | toggle | status]")
                return
            end
            if methods[option] then
                local called, ok, err = pcall(methods[option])
                if not called then report_error("Native presence HUD command failed"); return end
                if not ok then report_error(err); return end
                -- A panel toggle changes which sightings are redundant,
                -- even when no new network message has arrived.
                if sightings_hud then pcall(sightings_hud.StateChanged) end
            end
            report("Alliance HUD: " .. presence_hud.Status())
        elseif string.lower(args[2]) == "refresh" and not args[3] then
            local ok, err = session.RefreshPresence()
            if not ok then report_error("Presence refresh not sent: " .. tostring(err))
            else report("Refreshing live presence") end
        else report_error("Usage: /skynet presence [refresh | hud [on | off | toggle | status]]") end
        return
    end
    local cache = session.GetPresence()
    if cache.state == "ready" then display_presence(cache, true); return end
    if cache.state == "loading" or cache.state == "paused" then
        report("Live presence: " .. cache.state)
        return
    end
    local id, err = session.ListPresence()
    if not id then report_error("Presence list not sent: " .. tostring(err)) end
end

-- A local diagnostic; no fabricated scans and no extra network requests.
local function scans_command(args)
    local mode = args[2] and string.lower(args[2]) or "status"
    if args[3] or (mode ~= "status" and mode ~= "probe") then
        report_error("Usage: /skynet scans [status | probe]"); return
    end
    local status = session.GetAsteroidScanStatus()
    report("Asteroid scans: " .. status.queued .. " queued, " .. (status.pending and "one pending" or "none pending"))
    local last = status.last_result
    if last then
        report("Last scan result: " .. last.state .. (last.scope and " (" .. last.scope .. ")" or "")
            .. ", sector " .. tostring(last.sector) .. ", object " .. tostring(last.object_id)
            .. (last.reason and " - " .. last.reason or ""))
    else
        report("No asteroid scan result in this login yet")
    end
    if not last_scan then report("No TARGET_SCANNED event received yet"); return end
    report("Last scan capture: " .. last_scan.reason)
    if mode == "probe" then
        report("Scan event: node " .. tostring(last_scan.node) .. ", object " .. tostring(last_scan.object)
            .. ", radar " .. tostring(last_scan.radar_node) .. "/" .. tostring(last_scan.radar_object)
            .. ", sector " .. tostring(last_scan.sector))
        local text = string.gsub(last_scan.text, "\r", "\\r")
        text = string.gsub(text, "\n", "\\n")
        report("Scan text: " .. string.gsub(text, "[%c]", "?"))
    end
end

local function sightings_command(args)
    if not ready() then return end
    if args[2] then
        local sub = string.lower(args[2])
        if sub == "hud" then
            if not sightings_hud then report_error("Native sightings HUD unavailable"); return end
            local method = string.lower(args[3] or "status")
            local methods = {on = sightings_hud.Enable, off = sightings_hud.Disable, toggle = sightings_hud.Toggle}
            if args[4] or (method ~= "status" and not methods[method]) then
                report_error("Usage: /skynet sightings hud [on | off | toggle | status]"); return
            end
            if methods[method] and not pcall(methods[method]) then
                report_error("Native sightings HUD command failed"); return
            end
            report("Sightings HUD: " .. sightings_hud.Status())
        elseif sub == "refresh" and not args[3] then
            local ok, err = session.RefreshSightings()
            if not ok then report_error(err) else report("Refreshing sighting access") end
        elseif sub == "probe" and not args[3] then
            local players, sector = sighting_observer.Scan()
            if not players then report_error(sector); return end
            report("Confirmed local contacts (" .. #players .. "):")
            for _, player in ipairs(players) do report_character("", player.name, player.id) end
        else report_error("Usage: /skynet sightings [refresh | probe | hud [on | off | toggle | status]]") end
        return
    end
    local data = session.GetSightings()
    if data.state ~= "ready" then
        report("Sightings: " .. data.state .. (data.reason and " - " .. data.reason or ""))
        return
    end
    report("Sighting access: report " .. (data.can_report and "yes" or "no")
        .. ", receive " .. (data.can_receive and "yes" or "no"))
    if not data.can_receive then return end
    report("Recent sightings (" .. #data.sightings .. ", last reported locations):")
    for _, row in ipairs(data.sightings) do
        report_remote_character("", row.name, appearance.CopyFields(row, {}), " - " .. row.sector_name
            .. " (" .. row.age_seconds .. "s ago, seen by " .. row.observer.name .. ")")
    end
end

local function help()
    report("/skynet server - Show server settings")
    report("/skynet server set <host> <port> - Save a new server")
    report("/skynet server reset - Restore the default server")
    report("/skynet server auto [on | off] - Automatic connection preference")
    report("/skynet connect - Connect to the server")
    report("/skynet disconnect - Close the connection")
    report("/skynet status - Show connection status")
    report("/skynet ping - Test the connection")
    report("/skynet account - Show account status")
    report("/skynet account character - Show the current permanent VO character ID")
    report("/skynet account set <username> <password> - Save game credentials")
    report("/skynet account clear - Clear saved game credentials")
    report("/skynet account auto [on | off] - Automatic login preference")
    report("/skynet account login [<username> <password>] - Game login")
    report("/skynet account logout - End game login")
    report("/skynet settings - Show synchronized plugin settings")
    report("/skynet settings refresh - Refresh plugin settings from the server")
    report("/skynet presence - List online alliance characters and sectors")
    report("/skynet presence refresh - Reload the live alliance roster")
    report("/skynet presence hud [on | off | toggle | status] - Native alliance presence panel")
    report("/skynet scans [status | probe] - Check automatic asteroid scan capture")
    report("/skynet sightings - List recent alliance sightings")
    report("/skynet sightings refresh - Refresh sighting access")
    report("/skynet sightings hud [on | off | toggle | status] - Native player sightings panel")
    report("/skynet sightings probe - List confirmed local contacts without sending a report")
    report("/skynet standing - Show alliance standings cache status")
    report("/skynet standing refresh - Reload the alliance standings cache")
    report("/skynet standing target - Show the current target's cached standing")
    report("/skynet standing set <ally | neutral | kos> [note] - Set target standing")
    report("/skynet standing remove - Remove target standing")
    report("/skynet warranty grant <seconds> - Grant or extend target protection")
    report("/skynet warranty revoke - Remove target protection")
    report("/skynet test json - Test the JSON codec")
    report("/skynet test framing - Test message framing")
    report("/skynet test target - Compare the current target's VO character IDs")
    report("/skynet test faction - Check native faction colors and guild tag")
    report("/skynet chat public <message> - Send to Skynet public chat")
    report("/skynet chat alliance <message> - Send to Skynet alliance chat")
    report("/say_public and /say_alliance - Open native flight chat prompts")
    report("/skynet chat native [on | off | status] - Enable, disable or check native station/PDA selectors")
    report("/skynet help - Show this list")
end

local commands = {
    connect = connect, disconnect = disconnect, status = status_command,
    ping = ping, help = help,
}
local tests = {json = run_probe, framing = run_frame_probe, target = run_target_probe,
    faction = run_faction_probe}

-- VO calls command handlers with the command name and a table of words.
-- Keep the command name separate from its subcommands and arguments.
RegisterUserCommand("skynet", function(_, args)
    if args == nil or args[1] == nil then
        help()
        return
    end
    local name = string.lower(args[1])
    if name == "server" then
        server_command(args)
        return
    end
    if name == "account" then
        account_command(args)
        return
    end
    if name == "settings" then
        remote_settings_command(args)
        return
    end
    if name == "presence" then
        presence_command(args)
        return
    end
    if name == "scans" then
        scans_command(args)
        return
    end
    if name == "sightings" then
        sightings_command(args)
        return
    end
    if name == "standing" then
        standing_command(args)
        return
    end
    if name == "chat" then
        chat_command(args)
        return
    end
    if name == "warranty" then
        warranty_command(args)
        return
    end
    if name == "test" then
        local test = args[2] and tests[string.lower(args[2])]
        if not test or args[3] ~= nil then
            report_error("Usage: /skynet test [json | framing | target | faction]")
            return
        end
        test()
        return
    end
    local command = commands[name]
    if not command then
        report_error("Unknown command. Use /skynet help.")
    elseif args[2] ~= nil then
        report_error("Usage: /skynet " .. name)
    else
        command()
    end
end)

if session then
    -- Load plugin-relative code at initialization, not in later game events.
    local hud_ok, target_hud = pcall(function()
        return dofile("Skynet/native_target.lua")(function() return in_game and not unloading end)
    end)
    if not hud_ok then target_hud = nil end
    local ok_notice, result = pcall(function()
        return dofile("Skynet/target_notice.lua")(session, function()
            local name, id = inspect_target(false, true)
            if not id then return nil end
            local ok, self_id = pcall(function() return GetCharacterID() end)
            if ok and id ~= self_id then return name, id end
        end, function(name, id, message) report_character("", name, id, ": " .. message) end,
            function() return Timer() end, target_hud)
    end)
    if ok_notice then target_notice = result
    else report_error("Target notifications unavailable: " .. tostring(result)) end
    local charinfo_ok, charinfo_result = pcall(function()
        local edits = dofile("Skynet/charinfo_edits.lua")(session)
        return dofile("Skynet/native_charinfo.lua")(session, function() return Timer() end,
            function() return in_game and not unloading end, edits, report_error)
    end)
    if charinfo_ok then native_charinfo = charinfo_result
    else report_error("Native character info adapter unavailable") end
    local chat_ok, chat_result = pcall(function()
        return dofile("Skynet/native_chat.lua")(session.SendChat, report, report_error,
            function() return in_game and not unloading end, output.chat_prompt)
    end)
    if chat_ok then native_chat = chat_result
    else report_error("Native chat adapter unavailable") end
    local panel_factory
    local presence_ok, presence_result = pcall(function()
        panel_factory = dofile("Skynet/native_presence_hud.lua")
        return panel_factory(session,
            function() return in_game and not unloading end,
            output.character_label, remote_appearance, appearance.GetFaction)
    end)
    if presence_ok then presence_hud = presence_result
    else report_error("Native presence HUD unavailable") end
    local sight_hud_ok, sight_hud_result = pcall(function()
        local function spot_appearance(row)
            local info = appearance.CopyFields(row, {})
            if row.vo_character_id and (not info.faction_id or info.guild_tag == nil) then
                local ok, name = pcall(function() return GetPlayerName(row.vo_character_id) end)
                if ok and name == row.name then
                    local local_info = appearance.GetCharacter(row.vo_character_id) or {}
                    if not info.faction_id then info.faction_id = local_info.faction_id end
                    if info.guild_tag == nil then info.guild_tag = local_info.guild_tag end
                end
            end
            return remote_appearance(info)
        end
        local function local_sector_faction(sector)
            local ok, faction = pcall(function()
                if GetCurrentSectorid() == sector then return tonumber((GetSectorAlignment())) end
            end)
            if ok and valid_sector(faction) then return faction end
        end
        return dofile("Skynet/native_sightings_hud.lua")(panel_factory, session,
            function() return in_game and not unloading end,
            output.character_label, spot_appearance, appearance.GetFaction, function() return Timer() end,
            local_sector_faction, function()
                return presence_hud and presence_hud.DisplayedLocations() or {}
            end)
    end)
    if sight_hud_ok then sightings_hud = sight_hud_result
    else report_error("Native sightings HUD unavailable") end
    sighting_observer = dofile("Skynet/sighting_observer.lua")(session, function() return Timer() end,
        function()
            if unloading or not in_game or not already_in_game() then return end
            local sector = GetCurrentSectorid()
            if not valid_sector(sector) then return end
            local id = GetCharacterID()
            local account = session.GetAccount()
            -- A local diagnostic can run without a Skynet login, but never
            -- observe under a stale login for a different game character.
            if account.state == "logged_in" and account.character.vo_character_id ~= id then return end
            return sector, id
        end, function(fn) ForEachPlayer(fn) end,
        function(id) return GetPlayerName(id) end, function(name) return GetCharacterIDByName(name) end,
        appearance.GetCharacter, function() return tonumber((GetSectorAlignment())) end)

    local lifecycle = {}
    function lifecycle:UNLOAD_INTERFACE()
        unloading, in_game = true, false
        last_scan, scan_transition = nil, true
        if presence_hud then pcall(presence_hud.StopGame) end
        if sightings_hud then pcall(sightings_hud.StopGame) end
        sighting_observer.Reset()
        if native_chat then pcall(native_chat.StopGame) end
        if target_notice then target_notice.Stop() end
        if native_charinfo then native_charinfo.Stop() end
        session.Stop()
    end
    function lifecycle:PLAYER_LOGGED_OUT()
        in_game, auto_attempted = false, false
        last_scan, scan_transition = nil, true
        if presence_hud then pcall(presence_hud.StopGame) end
        if sightings_hud then pcall(sightings_hud.StopGame) end
        sighting_observer.Reset()
        if native_chat then pcall(native_chat.StopGame) end
        if target_notice then target_notice.Reset() end
        if native_charinfo then pcall(native_charinfo.Reset) end
        session.Disconnect()
    end
    lifecycle.SERVER_DISCONNECTED = lifecycle.PLAYER_LOGGED_OUT
    function lifecycle:PLAYER_ENTERED_GAME()
        if unloading then return end
        if not in_game then in_game, auto_attempted, scan_transition = true, false, false end
        if native_chat then pcall(native_chat.Resume) end
        if presence_hud then pcall(presence_hud.HUDShown) end
        if sightings_hud then pcall(sightings_hud.HUDShown) end
        maybe_auto_connect()
        maybe_auto_login()
    end
    function lifecycle:HUD_SHOW()
        if presence_hud and not unloading then pcall(presence_hud.HUDShown) end
        if sightings_hud and not unloading then pcall(sightings_hud.HUDShown) end
    end
    function lifecycle:HUD_HIDE()
        if presence_hud and not unloading then pcall(presence_hud.HUDHidden) end
        if sightings_hud and not unloading then pcall(sightings_hud.HUDHidden) end
    end
    function lifecycle:HUD_RELOADED()
        if presence_hud and not unloading then pcall(presence_hud.HUDShown) end
        if sightings_hud and not unloading then pcall(sightings_hud.HUDShown) end
    end
    function lifecycle:PLAYER_ENTERED_SECTOR()
        if native_chat and not unloading then pcall(native_chat.Resume) end
        maybe_auto_login()
        sighting_observer.Schedule()
    end
    function lifecycle:PLAYER_LEFT_SECTOR()
        sighting_observer.Schedule()
    end
    function lifecycle:TARGET_CHANGED()
        if target_notice and not unloading then target_notice.TargetChanged() end
    end
    function lifecycle:SECTOR_CHANGED(_, sector)
        scan_transition = true
        sighting_observer.Reset()
        refresh_presence(sector, true)
        sighting_observer.Schedule()
        if target_notice then target_notice.Reset() end
        if native_charinfo then pcall(native_charinfo.Reset) end
    end
    function lifecycle:SECTOR_LOADED()
        scan_transition = false
        refresh_presence()
        sighting_observer.Schedule()
        if presence_hud and not unloading then pcall(presence_hud.StateChanged) end
        if sightings_hud and not unloading then pcall(sightings_hud.StateChanged) end
    end
    function lifecycle:TARGET_SCANNED(_, text, node, object)
        if unloading then return end
        -- Keep the most recent event for the local probe, even if it is
        -- rejected before parsing. This distinguishes a missing event
        -- from an unexpected payload or a sector transition.
        local previous_reason = last_scan and last_scan.reason
        last_scan = {text = type(text) == "string" and string.sub(text, 1, 4096)
            or "(" .. type(text) .. ")", node = node, object = object}
        if not in_game or not already_in_game() then
            last_scan.reason = "Not in game"; return
        end
        if scan_transition then
            last_scan.reason = "Sector transition in progress"; return
        end
        if type(text) ~= "string" or #text > 4096 then
            last_scan.reason = "Invalid scan text"; return
        end
        -- Only mineral events can report asteroids. Cargo and other
        -- scans stay local and do not even require a radar lookup.
        if not string.find(text, "Minerals", 1, true) then
            last_scan.reason = "Not a mineral scan"; return
        end
        -- All VO getters run during the event; never look up the target
        -- later when an RPC finishes or a timer fires.
        local read, sector, selected_node, selected_object = pcall(function()
            local current_sector = GetCurrentSectorid()
            local radar_node, radar_object = radar.GetRadarSelectionID()
            return current_sector, radar_node, radar_object
        end)
        last_scan.sector = read and sector or nil
        last_scan.radar_node, last_scan.radar_object = selected_node, selected_object
        if not read then last_scan.reason = "Radar or sector unavailable"; return end
        local message, signature = asteroid_scan.Capture(text, node, object, sector, selected_node, selected_object)
        if not message then last_scan.reason = signature; return end
        local ok, reason = session.QueueAsteroidScan(message, signature)
        last_scan.reason = reason or (ok and "queued" or "not sent")
        if not ok and reason ~= previous_reason and reason ~= "Log in as the current VO character" then
            report_error("Asteroid scan not queued: " .. tostring(reason))
        end
    end
    function lifecycle:CHARINFOMENU_TOGGLE()
        if native_charinfo and not unloading then pcall(native_charinfo.Toggle) end
    end
    pcall(RegisterEvent, lifecycle, "CHARINFOMENU_TOGGLE")
    local scan_registered, scan_result = pcall(RegisterEvent, lifecycle, "TARGET_SCANNED")
    if not scan_registered or scan_result == false then report_error("Automatic asteroid scans unavailable") end
    RegisterEvent(lifecycle, "TARGET_CHANGED")
    RegisterEvent(lifecycle, "SECTOR_CHANGED")
    RegisterEvent(lifecycle, "SECTOR_LOADED")
    RegisterEvent(lifecycle, "UNLOAD_INTERFACE")
    RegisterEvent(lifecycle, "PLAYER_LOGGED_OUT")
    RegisterEvent(lifecycle, "SERVER_DISCONNECTED")
    RegisterEvent(lifecycle, "PLAYER_ENTERED_GAME")
    pcall(RegisterEvent, lifecycle, "HUD_SHOW")
    pcall(RegisterEvent, lifecycle, "HUD_HIDE")
    pcall(RegisterEvent, lifecycle, "HUD_RELOADED")
    RegisterEvent(lifecycle, "PLAYER_ENTERED_SECTOR")
    pcall(RegisterEvent, lifecycle, "PLAYER_LEFT_SECTOR")

    local api = {
        version = 1,
        Connect = session.Connect, Disconnect = session.Disconnect,
        Status = session.Status, Request = session.Request, SendChat = session.SendChat,
        Login = login, Logout = session.Logout, GetAccount = session.GetAccount,
        GetAccountSettings = session.GetAccountSettings,
        GetRemoteSettings = session.GetRemoteSettings,
        RefreshRemoteSettings = session.RefreshRemoteSettings,
        GetStandings = session.GetStandings, GetStanding = session.GetStanding,
        RefreshStandings = session.RefreshStandings, ListPresence = session.ListPresence,
        GetPresence = session.GetPresence, RefreshPresence = session.RefreshPresence,
        GetSightings = session.GetSightings, RefreshSightings = session.RefreshSightings,
        SetCredentials = session.SetCredentials, ClearCredentials = session.ClearCredentials,
        SetAutoLogin = set_auto_login,
        GetServer = session.GetServer, SetServer = session.SetServer,
        ResetServer = session.ResetServer,
        GetAutoConnect = session.GetAutoConnect, SetAutoConnect = set_auto_connect,
        Print = report, PrintError = report_error,
        GetCharacterAppearance = appearance.GetCharacter,
        GetFactionAppearance = appearance.GetFaction,
        PrintCharacter = report_remote_character,
    }
    -- declare is used by VO plugins to publish shared globals. Older
    -- versions of the game also allow a normal global assignment.
    local ok = pcall(function() declare("SkynetClient", api) end)
    if not ok then ok = pcall(function() SkynetClient = api end) end
    if ok then
        emit("SKYNET_CLIENT_READY", {version = api.version})
    else
        report_error("Could not publish SkynetClient API")
    end
    initialized = true
    if not in_game and not unloading then in_game = already_in_game() end
    -- Also start native adapters when VO reloads the interface in-game.
    if presence_hud and not unloading then pcall(presence_hud.HUDShown) end
    if sightings_hud and not unloading then pcall(sightings_hud.HUDShown) end
    if native_chat and not unloading then pcall(native_chat.Resume) end
    maybe_auto_connect()
    maybe_auto_login()
end
