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

    -- Test the complete-document decoder itself, not a probe-only
    -- trailing-data check that could hide a production decoder gap.
    local function decode(text)
        local value, pos, err = json.decode(text)
        if err then return nil, err end
        if type(pos) ~= "number" then return nil, "missing end position" end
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

    check("expected Lunajson version", function()
        return json.version == "Lunajson 1.2.4 (VO strict port)"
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

    emit("Strict JSON policy checks:")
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
        return err ~= nil
    end)

    emit("Additional encoder policy checks:")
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

    -- Boundaries and regression checks for the strict adapter.
    local function rejected(text)
        local value, err = decode(text)
        return value == nil and err ~= nil
    end
    local function encode_rejected(value)
        return not pcall(json.encode, value)
    end
    check("UTF-8 valid boundary code points", function()
        local s = string.char(0x7F, 0xC2, 0x80, 0xDF, 0xBF,
            0xE0, 0xA0, 0x80, 0xED, 0x9F, 0xBF,
            0xEE, 0x80, 0x80, 0xF0, 0x90, 0x80, 0x80,
            0xF4, 0x8F, 0xBF, 0xBF)
        return decode(json.encode(s)) == s
    end)
    check("UTF-8 reject malformed sequences in values and keys", function()
        local bad = {
            string.char(0x80), string.char(0xC0, 0x80), string.char(0xC1, 0xBF),
            string.char(0xC2), string.char(0xE0, 0x9F, 0xBF),
            string.char(0xED, 0xA0, 0x80), string.char(0xE2, 0x82),
            string.char(0xF0, 0x8F, 0xBF, 0xBF),
            string.char(0xF4, 0x90, 0x80, 0x80),
            string.char(0xF5, 0x80, 0x80, 0x80),
            string.char(0xF0, 0x90, 0x80), string.char(0xC2, 0x41),
        }
        for _, s in pairs(bad) do
            if not rejected('"' .. s .. '"')
                or not rejected('{"' .. s .. '":1}')
                or not encode_rejected(s)
                or not encode_rejected({[s] = 1}) then return false end
        end
        return decode('"ok"') == "ok"
    end)
    check("duplicate decoded keys including null and false", function()
        return rejected([[{"a":null,"\u0061":2}]])
            and rejected([[{"a":false,"a":true}]])
            and rejected('{"outer":{"a":1,"a":2}}')
            and rejected('{"' .. cafe .. '":1,"Caf\\u00e9":2}')
            and decode('{"a":1,"b":{"a":2}}').b.a == 2
    end)
    check("both positive and negative exponent overflow", function()
        return rejected("1e999") and rejected("-1e999")
            and rejected("0.1e999") and rejected("-0.1e999")
            and rejected('{"n":1e999}') and decode("1e100") == 1e100
    end)
    check("depth boundary on decode", function()
        local function nested(n)
            return string.rep("[", n) .. "0" .. string.rep("]", n)
        end
        return decode(nested(32)) ~= nil and rejected(nested(33))
            and decode('{"ok":true}').ok == true
    end)
    check("depth boundary on encode", function()
        local value = 0
        for i = 1, 32 do value = {value} end
        return #json.encode(value) == 65 and encode_rejected({value})
    end)
    check("mixed container depth", function()
        local head, tail = string.rep('{"a":[', 16), string.rep(']}', 16)
        return decode(head .. '0' .. tail) ~= nil
            and rejected(head .. '{}' .. tail)
    end)
    check("reject oversized input and output", function()
        local s = string.rep("a", 65534)
        return #json.encode(s) == 65536 and decode(json.encode(s)) == s
            and rejected('"' .. s .. 'a"')
            and encode_rejected(s .. "a")
    end)
    check("escaped output counts toward byte limit", function()
        local s = string.rep(string.char(0), 10922)
        return #json.encode(s) == 65534
            and encode_rejected(s .. string.char(0))
    end)
    check("marked array must be dense", function()
        return encode_rejected({[0] = 3, [1] = 1, [3] = 3})
            and encode_rejected({[0] = 1, label = "bad"})
            and json.encode({[0] = 3, [1] = 1, [2] = json.null, [3] = false})
                == "[1,null,false]"
    end)
    check("reject invalid array indices and markers", function()
        return encode_rejected({[1] = 1, [2.5] = 2})
            and encode_rejected({[1] = 1, [-2] = 2})
            and encode_rejected({[0] = 1e100})
            and encode_rejected({[0] = math.huge})
            and encode_rejected({[0] = "1"})
    end)
    check("ordinary dense and empty table encoding", function()
        return json.encode({true, false, json.null}) == "[true,false,null]"
            and json.encode({[0] = 0}) == "[]" and json.encode({}) == "{}"
    end)
    check("shared tables allowed without unbounded expansion", function()
        local t = {1}
        if json.encode({t, t}) ~= "[[1],[1]]" then return false end
        for i = 1, 25 do t = {t,t} end
        return encode_rejected(t) and json.encode({1}) == "[1]"
    end)
    check("direct complete document decoder rejects trailing data", function()
        local _, _, err = json.decode("{}{}")
        local _, _, spaced = json.decode("{} \t\r\n")
        local _, _, wrong = json.decode({})
        return err ~= nil and spaced == nil and wrong ~= nil
    end)

    emit(string.format("JSON compatibility: %d passed, %d failed", passed, failed))
    emit(string.format("JSON policy observations: %d warnings / %d checks",
        warnings, observations))
    return {passed = passed, failed = failed, warnings = warnings,
        observations = observations}
end

return Probe
