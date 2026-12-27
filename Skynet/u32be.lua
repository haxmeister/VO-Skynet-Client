-- Four-byte unsigned big-endian payload length, followed by the payload.
-- Lua 5.1 has neither string.pack nor native bit operators. All U32
-- values can be represented exactly by its double precision numbers.
local U32BE = {}
local floor, min = math.floor, math.min
local byte, char, sub = string.byte, string.char, string.sub
local concat = table.concat

function U32BE.encode(payload, max_bytes)
    if type(payload) ~= "string" then return nil, "expected payload string" end
    local n = #payload
    if n > max_bytes or n > 4294967295 then
        return nil, "frame exceeds payload limit"
    end
    return char(floor(n / 16777216) % 256,
        floor(n / 65536) % 256, floor(n / 256) % 256, n % 256) .. payload
end

-- Each parser belongs to one connection. It keeps at most one partial
-- header and one bounded partial payload, even across many TCP reads.
-- Collect fragments in a table rather than repeatedly copying a growing
-- string. When the receiver returns false, stop delivering frames.
function U32BE.new(max_bytes, on_frame)
    local parser = {}
    local header, parts, length, received = "", {}, nil, 0
    local failed = false

    local function fail(reason)
        header, parts, length, received = "", {}, nil, 0
        failed = true
        return nil, reason
    end

    function parser:Feed(data)
        if failed then return nil, "framer already failed" end
        if type(data) ~= "string" then return fail("expected TCP bytes") end
        local pos, last = 1, #data
        while pos <= last do
            if length == nil then
                local n = min(4 - #header, last - pos + 1)
                header = header .. sub(data, pos, pos + n - 1)
                pos = pos + n
                if #header < 4 then break end
                local a, b, c, d = byte(header, 1, 4)
                length = ((a * 256 + b) * 256 + c) * 256 + d
                header = ""
                if length > max_bytes then
                    return fail("frame exceeds payload limit")
                end
            end

            local n = min(length - received, last - pos + 1)
            if n > 0 then
                parts[#parts + 1] = sub(data, pos, pos + n - 1)
                received, pos = received + n, pos + n
            end
            if received == length then
                local payload = concat(parts)
                parts, length, received = {}, nil, 0
                if on_frame(payload) == false then return false end
            end
        end
        return true
    end

    -- A clean TCP EOF is only a framing boundary if no frame is partial.
    function parser:AtBoundary()
        return not failed and length == nil and #header == 0
    end

    return parser
end

return U32BE
