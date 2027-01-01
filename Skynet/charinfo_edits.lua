-- Permission snapshot for the native K editor. The server still
-- authorizes every write; this snapshot only gates local controls.
return function(session)
    local editor = {}
    local permissions, pending
    local function same(a,b)
        return a and b and a.connection_id ~= nil and a.character_id ~= nil and a.alliance_id ~= nil
            and a.connection_id == b.connection_id and a.character_id == b.character_id
            and a.alliance_id == b.alliance_id
    end
    local function copy(scope)
        return {connection_id=scope.connection_id,character_id=scope.character_id,alliance_id=scope.alliance_id}
    end
    local function valid_id(id)
        return type(id) == "number" and id >= 1 and id <= 999999999999999 and id == math.floor(id)
    end
    function editor.Invalidate()
        permissions, pending = nil, nil
    end
    function editor.Open()
        -- Retry a failed permission read only on a new opening, not
        -- every countdown tick. Successful snapshots survive closing.
        if permissions and permissions.failed then permissions=nil end
    end
    function editor.Observe(scope)
        if not scope or scope.state ~= "ready" then editor.Invalidate(); return end
        if permissions and not same(permissions,scope) then permissions=nil end
        if pending and not same(pending,scope) then pending=nil end
        if permissions or pending then return end
        local status = session.Status()
        if status.account_state ~= "logged_in" or status.connection_id ~= scope.connection_id
            or status.pending ~= 0 then return end
        local token = copy(scope)
        pending=token
        local id = session.Request({action="alliance.status"},"alliance.status_result")
        if pending ~= token then return end
        if id then token.request_id=id
        else
            pending=nil
            permissions=copy(scope)
            permissions.failed=true
        end
    end
    function editor.Result(data)
        if not pending or not pending.request_id or data.action ~= "alliance.status"
            or data.request_id ~= pending.request_id or data.connection_id ~= pending.connection_id then return end
        local token=pending
        pending=nil
        local scope=session.GetStandings()
        if scope.state ~= "ready" or not same(token,scope) then return end
        local info=copy(scope)
        permissions=info
        local reply=data.message
        local alliance=type(reply)=="table" and reply.alliance
        local list=type(alliance)=="table" and alliance.permissions
        local count=type(list)=="table" and list[0]
        if not data.received or type(reply)~="table" or (reply.ok ~= 1 and reply.ok ~= true)
            or type(alliance)~="table" or alliance.id~=scope.alliance_id
            or type(count)~="number" or count<0 or count>64 or count~=math.floor(count) then
            info.failed=true
            return
        end
        local standing,warranty=false,false
        for i=1,count do
            local permission=list[i]
            if type(permission)~="string" then info.failed=true; return end
            if permission=="standing_write" then standing=true end
            if permission=="warranty_write" then warranty=true end
        end
        info.standing,info.warranty=standing,warranty
    end
    function editor.Allowed(scope)
        if not scope or scope.state~="ready" or not same(permissions,scope) then return false,false end
        return permissions.standing==true,permissions.warranty==true
    end

    -- Pure duration validation. The server's bound is per grant, not
    -- total active protection. A grant adds to an active warranty.
    local factors={1,60,3600,86400}
    function editor.Duration(amount,unit)
        if type(amount)~="string" or #amount>9 or not amount:match("^[1-9]%d*$") then return nil end
        local n=tonumber(amount)
        local index=tonumber(unit)
        local factor=index and factors[index]
        if not n or not factor or n>math.floor(315360000/factor) then return nil end
        return n*factor
    end

    function editor.Send(scope,name,id,operation,seconds)
        local fresh=session.GetStandings()
        local status=session.Status()
        local account=session.GetAccount()
        if fresh.state~="ready" or not same(scope,fresh) or status.account_state~="logged_in"
            or status.connection_id~=scope.connection_id or account.state~="logged_in"
            or account.connection_id~=scope.connection_id or not account.character
            or account.character.id~=scope.character_id then
            return nil,"Skynet alliance access changed; reopen the character information"
        end
        if status.pending~=0 then return nil,"Wait for the pending Skynet request before editing" end
        if not valid_id(id) or type(name)~="string" or name=="" then return nil,"Character identity not confirmed" end
        local standing,warranty=editor.Allowed(fresh)
        local fields={vo_character_id=id}
        if operation=="ally" or operation=="neutral" or operation=="kos" then
            if not standing then return nil,"Alliance standing edit permission required" end
            local entry,err=session.GetStanding(id)
            if err then return nil,err end
            fields.action,fields.name,fields.standing="standing.set",name,operation
            -- The K buttons change only standing. Preserve the latest
            -- cached note instead of silently overwriting it.
            fields.note=entry and entry.note or ""
        elseif operation=="clear" then
            if not standing then return nil,"Alliance standing edit permission required" end
            fields.action="standing.remove"
        elseif operation=="grant" then
            if not warranty then return nil,"Alliance warranty edit permission required" end
            if type(seconds)~="number" or seconds<1 or seconds>315360000 or seconds~=math.floor(seconds) then
                return nil,"Invalid warranty duration"
            end
            fields.action,fields.name,fields.duration_seconds="warranty.grant",name,seconds
        elseif operation=="revoke" then
            if not warranty then return nil,"Alliance warranty edit permission required" end
            fields.action="warranty.revoke"
        else return nil,"Unknown Skynet edit" end
        local request,err=session.Request(fields,fields.action.."_result")
        if not request then return nil,err or "Could not send Skynet edit" end
        return true
    end
    return editor
end
