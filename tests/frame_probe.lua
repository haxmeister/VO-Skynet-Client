-- Runs in VO and in the restricted test harness, without sockets.
local Probe = {}

function Probe.run(U32BE, emit)
    local passed, failed = 0, 0
    local function check(name, fn)
        local ok, value = pcall(fn)
        if ok and value == true then passed = passed + 1
        else failed = failed + 1; emit("FAIL " .. name) end
    end
    local max = 65536
    local function frame(payload) return U32BE.encode(payload, max) end
    local ping = '{"action":"system.ping"}'
    check("network byte order and NUL octets", function()
        return frame(ping) == string.char(0, 0, 0, 24) .. ping
            and frame("abc") == string.char(0, 0, 0, 3) .. "abc"
            and frame("") == string.char(0, 0, 0, 0)
    end)
    check("UTF-8 byte length, not code points", function()
        local payload = string.char(0xC3, 0xA9, 0xF0, 0x9F, 0x9A, 0x80)
        return frame(payload) == string.char(0, 0, 0, 6) .. payload
    end)
    check("header split at each position", function()
        local wire = frame(ping)
        for i = 1, 4 do
            local seen = {}
            local decoder = U32BE.new(max, function(p) seen[#seen+1] = p end)
            if not decoder:Feed(wire:sub(1,i)) or #seen ~= 0 then return false end
            if decoder:AtBoundary() then return false end
            if not decoder:Feed(wire:sub(i+1)) or #seen ~= 1 or seen[1] ~= ping
                or not decoder:AtBoundary() then return false end
        end
        return true
    end)
    check("one byte at a time", function()
        local seen = {}
        local decoder = U32BE.new(max, function(p) seen[#seen+1] = p end)
        local wire = frame(ping)
        for i = 1, #wire do
            if not decoder:Feed(wire:sub(i,i)) then return false end
            if i < #wire and #seen ~= 0 then return false end
        end
        return #seen == 1 and seen[1] == ping and decoder:AtBoundary()
    end)
    check("coalesced binary frames and zero length", function()
        local seen = {}
        local decoder = U32BE.new(max, function(p) seen[#seen+1] = p end)
        local binary = string.char(0, 1, 255) .. "\n"
        return decoder:Feed(frame("") .. frame(binary) .. frame(ping))
            and #seen == 3 and seen[1] == "" and seen[2] == binary
            and seen[3] == ping and decoder:AtBoundary()
    end)
    check("complete frame and partial next frame", function()
        local seen = {}
        local decoder = U32BE.new(max, function(p) seen[#seen+1] = p end)
        local next_frame = frame(ping)
        return decoder:Feed(frame("first") .. next_frame:sub(1,7))
            and #seen == 1 and not decoder:AtBoundary()
            and decoder:Feed(next_frame:sub(8))
            and #seen == 2 and seen[2] == ping and decoder:AtBoundary()
    end)
    check("64 KiB payload boundary", function()
        local payload = string.rep("x", max)
        local wire = frame(payload)
        local seen
        local decoder = U32BE.new(max, function(p) seen = p end)
        if #wire ~= max + 4 or wire:sub(1,4) ~= string.char(0,1,0,0) then return false end
        for i = 1, #wire, 257 do
            if not decoder:Feed(wire:sub(i,i+256)) then return false end
        end
        return seen == payload and decoder:AtBoundary() and not frame(payload.."x")
    end)
    check("reject oversized length as soon as header arrives", function()
        local calls = 0
        local decoder = U32BE.new(max, function() calls = calls+1 end)
        if not decoder:Feed(string.char(0,1,0)) then return false end
        local ok, err = decoder:Feed(string.char(1))
        return ok == nil and err ~= nil and calls == 0
            and not decoder:AtBoundary() and not decoder:Feed(frame(ping))
    end)
    check("reject maximum U32 length", function()
        local decoder = U32BE.new(max, function() end)
        return decoder:Feed(string.char(255,255,255,255)) == nil
    end)
    check("stop on callback request", function()
        local n = 0
        local decoder = U32BE.new(max, function() n = n+1; return false end)
        return decoder:Feed(frame(ping) .. frame(ping)) == false and n == 1
    end)
    emit(string.format("U32BE framing: %d passed, %d failed", passed, failed))
    return {passed=passed, failed=failed}
end

return Probe
