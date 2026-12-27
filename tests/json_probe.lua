-- Small, repeatable JSON checks for VO and standalone Lua.
-- Does not use network, files, UI widgets, or package loading.
local Probe = {}

function Probe.run(json, emit)
    local passed, failed, warnings, observations = 0, 0, 0, 0
    local function check(name, fn)
        local ok, value = pcall(fn)
        if ok and value == true then
            passed = passed + 1
        else
            failed = failed + 1
            emit("FAIL " .. name .. (ok and "" or ": " .. tostring(value)))
        end
    end

    -- Decode an entire document, allowing only JSON whitespace after it.
    -- This position check is not a complete JSON grammar validator.
    local function decode(text)
        local value, pos, err = json.decode(text, 1, json.null)
        if err then return nil, err end
        if type(pos) ~= "number" then return nil, "missing end position" end
        if string.find(text, "[^ \t\r\n]", pos) then
            return nil, "trailing data"
        end
        return value, nil
    end

    local function observe(name, text)
        observations = observations + 1
        local ok, value, err = pcall(decode, text)
        if not ok then
            warnings = warnings + 1
            emit("WARN " .. name .. ": decoder raised an error")
        elseif err then
            emit("OK   " .. name .. ": rejected")
        else
            warnings = warnings + 1
            emit("WARN " .. name .. ": accepted")
        end
    end

    local function note(name, fn)
        observations = observations + 1
        local ok, value = pcall(fn)
        if ok and value == true then
            emit("OK   " .. name)
        else
            warnings = warnings + 1
            emit("WARN " .. name)
        end
    end

    emit("JSON evaluation: " .. tostring(json.version))

    check("expected dkjson version", function()
        return json.version == "Lunajson 1.2.4 (VO port)"
    end)
    check("encode ping", function()
        return json.encode({action = "system.ping"}) == '{"action":"system.ping"}'
    end)
    check("decode pong", function()
        local v = decode('{"action":"system.pong"}')
        return v and v.action == "system.pong"
    end)
    check("JSON booleans", function()
        local v = decode('[true,false]')
        return v and v[1] == true and v[2] == false
    end)
    check("nested arrays and objects", function()
        local v = decode('{"data":[{"ok":1},[2,3]]}')
        return v and v.data[1].ok == 1 and v.data[2][2] == 3
    end)
    check("positive exponent", function() return decode("1e+2") == 100 end)
    check("negative exponent", function() return decode("-1.25e-2") == -0.0125 end)
    check("fraction", function() return decode("12.5") == 12.5 end)

    local cafe = "Caf" .. string.char(195, 169)
    local rocket = string.char(240, 159, 154, 128)
    check("literal UTF-8", function()
        local value = cafe .. " " .. rocket
        return decode(json.encode(value)) == value
    end)
    check("escaped BMP Unicode", function()
        return decode([["Caf\u00e9"]]) == cafe
    end)
    check("escaped surrogate pair", function()
        return decode([["\uD83D\uDE80"]]) == rocket
    end)
    check("escaped slash", function() return decode([["a\/b"]]) == "a/b" end)
    check("quote and backslash", function()
        local s = 'a"b\\c'
        return decode(json.encode(s)) == s
    end)
    check("all 32 control bytes", function()
        for i = 0, 31 do
            local char = string.char(i)
            local encoded = json.encode(char)
            if string.find(encoded, char, 1, true)
               or decode(encoded) ~= char then return false end
        end
        return true
    end)
    check("escaped null byte", function()
        return decode([["\u0000"]]) == string.char(0)
    end)
    check("explicit JSON null", function()
        return json.null ~= nil and decode("null") == json.null
    end)
    check("null object field", function()
        local v = decode('{"sector":null}')
        return v and v.sector == json.null
            and json.encode(v) == '{"sector":null}'
    end)
    check("null array members", function()
        local v = decode('[null,1,null]')
        return v and v[1] == json.null and v[3] == json.null
            and json.encode(v) == '[null,1,null]'
    end)
    check("empty object and array", function()
        return json.encode(decode("{}")) == "{}"
            and json.encode(decode("[]")) == "[]"
    end)
    check("ordinary JSON whitespace", function()
        local v, err = decode(" \t\r\n {\"ok\":1} \r\n")
        return not err and v and v.ok == 1
    end)
    check("detect trailing data", function()
        local _, err = decode('{} garbage')
        return err ~= nil
    end)
    check("detect second document", function()
        local _, err = decode('{}{}')
        return err ~= nil
    end)
    check("unterminated string", function()
        local _, err = decode('"unfinished')
        return err ~= nil
    end)
    check("unterminated array", function()
        local _, err = decode('[1,2')
        return err ~= nil
    end)
    check("cyclic encode rejected", function()
        local t = {}
        t.self = t
        return not pcall(json.encode, t)
    end)
    check("unsupported encode rejected", function()
        return not pcall(json.encode, {fn = function() end})
    end)
    check("64 KiB server-sized frame", function()
        local prefix, suffix = '{"action":"test","text":"', '"}'
        local value = string.rep("a", 65536 - #prefix - #suffix)
        local wire = prefix .. value .. suffix
        local v, err = decode(wire)
        return not err and #wire == 65536 and v and v.text == value
            and #json.encode(v) == #wire
    end)

    -- Extra regression checks for the metatable-free port.
    check("root false", function()
        local v, err = decode("false")
        return not err and v == false
    end)
    check("array length marker", function()
        local a, o = decode("[]"), decode("{}")
        return a and a[0] == 0 and o and o[0] == nil
            and json.encode(a) == "[]" and json.encode(o) == "{}"
    end)
    check("truncated Unicode then valid input", function()
        local _, err = decode([["\u12"]])
        return err ~= nil and decode([["\u0041"]]) == "A"
    end)
    check("surrogate error then valid pair", function()
        local _, err = decode([["\uD800\u0041"]])
        return err ~= nil and decode([["\uD83D\uDE80"]]) == rocket
    end)
    check("truncated containers rejected", function()
        local _, objerr = decode('{"a":')
        local _, aryerr = decode('[1,')
        return objerr ~= nil and aryerr ~= nil
    end)
    check("invalid first byte then valid input", function()
        local _, err = decode(string.char(255))
        return err ~= nil and decode("123") == 123
    end)

    emit("Strictness observations (not compatibility failures):")
    observe("line comment", "// comment\n{}")
    observe("block comment", "/* comment */{}")
    observe("invalid escape", [["\q"]])
    observe("malformed Unicode escape", [["\u12G4"]])
    observe("raw control byte", '"' .. string.char(1) .. '"')
    observe("invalid UTF-8 byte", '"' .. string.char(255) .. '"')
    observe("unpaired surrogate", [["\uD800"]])
    observe("leading zero number", "01")
    observe("fraction with missing digit", "1.")
    observe("trailing object comma", '{"a":1,}')
    observe("trailing array comma", "[1,]")
    observe("missing object comma", '{"a":1 "b":2}')
    observe("missing array comma", "[1 2]")
    observe("duplicate member name", '{"a":1,"a":2}')
    observe("33 nested levels", string.rep("[", 33) .. "0" .. string.rep("]", 33))
    note("finite number policy: reject infinity on encode", function()
        return not pcall(json.encode, math.huge)
    end)
    note("finite number policy: reject NaN on encode", function()
        return not pcall(json.encode, 0/0)
    end)
    note("literal object key n survives round trip", function()
        local v = decode('{"n":3}')
        return v and json.encode(v) == '{"n":3}'
    end)
    note("reject overflow number rather than infinity", function()
        local v, err = decode("1e999")
        return err ~= nil or (type(v) == "number" and v < math.huge)
    end)

    emit("Additional encoder-policy observations:")
    note("reject invalid UTF-8 on encode", function()
        return not pcall(json.encode, string.char(255))
    end)
    note("reject sparse array rather than drop an element", function()
        return not pcall(json.encode, {[1] = 1, [3] = 3})
    end)
    note("reject mixed numeric and string keys", function()
        return not pcall(json.encode, {[1] = 1, label = "test"})
    end)
    note("reject negative array length", function()
        return not pcall(json.encode, {[0] = -1})
    end)
    note("reject fractional array length", function()
        return not pcall(json.encode, {[0] = 1.5, [1] = 1})
    end)
    note("reject array elements beyond the declared length", function()
        return not pcall(json.encode, {[0] = 1, [2] = 2})
    end)

    emit(string.format("JSON compatibility: %d passed, %d failed", passed, failed))
    emit(string.format("JSON policy observations: %d warnings / %d checks",
        warnings, observations))
    return {passed = passed, failed = failed, warnings = warnings,
        observations = observations}
end

return Probe
