-- Run from the root of the repo in an ordinary Lua interpreter.
local function load_candidate(loader)
    local decoder = loader("JSON/lunajson/decoder.lua")
    local encoder = loader("JSON/lunajson/encoder.lua")
    local adapter = loader("JSON/lunajson/adapter.lua")
    return adapter(decoder, encoder)
end

local TCP = assert(dofile("TCP/client.lua"))
local probe = assert(dofile("tests/json_probe.lua"))
assert(type(TCP.Connect) == "function")
print("Lua runtime: " .. _VERSION)
local result = probe.run(load_candidate(dofile), print)
assert(result.failed == 0, "JSON compatibility checks failed")
assert(result.warnings == 0, "JSON policy checks failed")

local restricted = assert(dofile("tests/restricted_loader.lua"))
local loader, env = restricted()
assert(rawget(env, "setmetatable") == nil and rawget(env, "getmetatable") == nil)
for _, name in ipairs({"setmetatable", "getmetatable", "require", "loadstring"}) do
    local ok, err = pcall(function() return env[name] end)
    assert(not ok and tostring(err):find("undeclared variable " .. name, 1, true))
end
local sandbox_json = load_candidate(loader)
assert(rawget(env, "json") == nil, "unexpected module global")
local sandbox = probe.run(sandbox_json, function() end)
assert(sandbox.failed == 0, "sandboxed JSON compatibility checks failed")
assert(sandbox.warnings == 0, "sandboxed JSON policy checks failed")
print("Restricted module load and compatibility (strict globals): PASS")
