-- SkyNet's strict JSON adapter. This module uses ordinary Lua 5.1
-- operations only; it does not need a package loader or metatables.
return function(newdecoder, newencoder)
    local max_depth, max_bytes = 32, 65536
    local decoder = newdecoder(max_depth)
    local encoder = newencoder()
    local json = {
        version = "Lunajson 1.2.4 (VO strict port)",
        null = {},
        max_depth = max_depth,
        max_bytes = max_bytes,
    }
    local null = json.null
    local byte, find = string.byte, string.find
    local floor, huge = math.floor, math.huge

    -- RFC 3629: reject overlong encodings, surrogates, code points
    -- above U+10FFFF, isolated continuation bytes and truncated input.
    -- ASCII (including control bytes) is valid UTF-8; JSON itself
    -- decides when those characters must be escaped.
    local function continuation(b)
        return b and b >= 0x80 and b <= 0xBF
    end

    local function valid_utf8(s)
        local i = 1
        while true do
            -- Skip ASCII runs using the Lua string library.
            i = find(s, "[\128-\255]", i)
            if not i then return true end
            local a, b, c, d = byte(s, i, i + 3)
            if a >= 0xC2 and a <= 0xDF then
                if not continuation(b) then return false end
                i = i + 2
            elseif a >= 0xE0 and a <= 0xEF then
                if not continuation(b) or not continuation(c)
                    or (a == 0xE0 and b < 0xA0)
                    or (a == 0xED and b > 0x9F) then return false end
                i = i + 3
            elseif a >= 0xF0 and a <= 0xF4 then
                if not continuation(b) or not continuation(c)
                    or not continuation(d)
                    or (a == 0xF0 and b < 0x90)
                    or (a == 0xF4 and b > 0x8F) then return false end
                i = i + 4
            else
                return false
            end
        end
    end

    -- One complete JSON document, not a stream parser. The caller
    -- receives a value (which may be false), next position, and error.
    function json.decode(text)
        if type(text) ~= "string" then return nil, nil, "expected JSON string" end
        if #text > max_bytes then return nil, nil, "JSON exceeds byte limit" end
        if not valid_utf8(text) then return nil, nil, "invalid UTF-8" end
        local ok, value, nextpos = pcall(decoder, text, 1, null, true)
        if not ok then return nil, nil, tostring(value) end
        if find(text, "[^ \t\r\n]", nextpos) then
            return nil, nil, "trailing data"
        end
        return value, nextpos, nil
    end

    -- Validate shape and a lower bound on encoded size before calling
    -- the encoder. This prevents silent data loss, large array loops,
    -- and unbounded expansion of shared or cyclic tables.
    local function validate(value)
        local remaining, active = max_bytes, {}

        local function spend(n)
            remaining = remaining - n
            if remaining < 0 then error("JSON exceeds byte limit", 2) end
        end

        local function check_string(s)
            spend(#s + 2) -- escaped output can only be larger
            if not valid_utf8(s) then error("invalid UTF-8", 2) end
        end

        local function positive_index(k)
            return type(k) == "number" and k > 0 and k <= max_bytes
                and k == floor(k)
        end

        local visit
        function visit(v, depth)
            local kind = type(v)
            if v == null then spend(4); return end
            if kind == "string" then check_string(v); return end
            if kind == "boolean" then spend(v and 4 or 5); return end
            if kind == "number" then
                if not (-huge < v and v < huge) then error("invalid number", 2) end
                spend(1)
                return
            end
            if kind ~= "table" then error("invalid JSON value type", 2) end
            depth = depth + 1
            if depth > max_depth then error("too deeply nested JSON", 2) end
            if active[v] then error("cyclic JSON table", 2) end
            active[v] = true
            spend(2) -- braces or brackets

            local marker = v[0]
            local array = marker ~= nil or v[1] ~= nil
            if marker ~= nil and (type(marker) ~= "number" or marker < 0
                or marker > max_bytes or marker ~= floor(marker)) then
                error("invalid array length marker", 2)
            end

            local count, largest = 0, 0
            for k, item in pairs(v) do
                if k ~= 0 or marker == nil then
                    if count > 0 then spend(1) end -- comma
                    count = count + 1
                    if array then
                        if not positive_index(k) or (marker ~= nil and k > marker) then
                            error("invalid array index", 2)
                        end
                        if k > largest then largest = k end
                    else
                        if type(k) ~= "string" then error("invalid object key", 2) end
                        check_string(k)
                        spend(1) -- colon
                    end
                    visit(item, depth)
                end
            end
            if array and (count ~= largest or (marker ~= nil and count ~= marker)) then
                error("sparse JSON array; use json.null for null elements", 2)
            end
            active[v] = nil
        end

        visit(value, 0)
    end

    function json.encode(value)
        validate(value)
        local text = encoder(value, null)
        -- The preflight size is a lower bound; escaping and number
        -- formatting may add bytes. Check the exact encoded size too.
        if #text > max_bytes then error("JSON exceeds byte limit", 2) end
        return text
    end

    return json
end
