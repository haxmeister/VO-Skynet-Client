-- Host-side test only. No part of this file runs inside VO.
-- Pass JSONTestSuite's test_parsing/*.json paths as arguments.
-- The corpus is downloaded by CI at a pinned revision.
local restricted = assert(dofile("tests/restricted_loader.lua"))
local load = restricted()
local json = load("JSON/lunajson/adapter.lua")(
    load("JSON/lunajson/decoder.lua"), load("JSON/lunajson/encoder.lua"))

-- These documents are allowed by the JSON grammar but SkyNet
-- intentionally rejects duplicate member names.
local policy = {
    ["y_object_duplicated_key.json"] = true,
    ["y_object_duplicated_key_and_value.json"] = true,
}

local function same(a, b)
    if a == json.null or b == json.null then return a == b end
    if type(a) ~= type(b) then return false end
    if type(a) ~= "table" then return a == b end
    for k, v in pairs(a) do
        if not same(v, b[k]) then return false end
    end
    for k in pairs(b) do
        if a[k] == nil then return false end
    end
    return true
end

local valid, invalid, extra, i_accept, i_reject, failed = 0, 0, 0, 0, 0, 0
for _, path in ipairs(arg) do
    local file = assert(io.open(path, "rb"))
    local input = assert(file:read("*a"))
    file:close()
    local name = assert(path:match("([^/]+)$"))
    local category = name:sub(1, 2)
    local ok, value, _, err = pcall(json.decode, input)
    local accepted = ok and err == nil
    local success = ok
    if ok then
        if policy[name] then
            success = not accepted
            extra = extra + 1
        elseif category == "y_" then
            success = accepted
            valid = valid + 1
            if success then
                local encoded_ok, output = pcall(json.encode, value)
                if encoded_ok then
                    local again, _, decode_err = json.decode(output)
                    success = not decode_err and same(value, again)
                else
                    success = false
                end
            end
        elseif category == "n_" then
            success = not accepted
            invalid = invalid + 1
        elseif category == "i_" then
            if accepted then i_accept = i_accept + 1
            else i_reject = i_reject + 1 end
        else
            success = false
        end
    end
    if not success then
        failed = failed + 1
        print("FAIL " .. name .. ": " .. tostring(ok and err or value))
    end
end

-- The counts also ensure that CI did not silently skip the corpus.
assert(valid == 93 and invalid == 188 and extra == 2
    and i_accept + i_reject == 35, "unexpected JSONTestSuite file counts")
print(string.format("JSONTestSuite: %d valid, %d invalid, %d policy exceptions",
    valid, invalid, extra))
print(string.format("Implementation-defined cases: %d accepted, %d rejected",
    i_accept, i_reject))
print("JSONTestSuite failures: " .. failed)
assert(failed == 0, "JSONTestSuite failures")
