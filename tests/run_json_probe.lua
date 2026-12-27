-- Run from the root of the repo in an ordinary Lua interpreter.
local json = assert(dofile("JSON/dkjson.lua"))
local TCP = assert(dofile("TCP/client.lua"))
local probe = assert(dofile("tests/json_probe.lua"))
assert(type(TCP.Connect) == "function")
print("Lua runtime: " .. _VERSION)
local result = probe.run(json, print)
assert(result.failed == 0, "JSON compatibility checks failed")

-- Simulate a restricted Lua sandbox with no require, package, debug,
-- load/loadstring, io, os, or network. This is not the real VO runtime.
local env = {
    pairs = pairs, type = type, tostring = tostring, tonumber = tonumber,
    getmetatable = getmetatable, setmetatable = setmetatable,
    error = error, pcall = pcall, select = select,
    math = math, string = string, table = table
}
local chunk
if _VERSION == "Lua 5.1" then
    chunk = assert(loadfile("JSON/dkjson.lua"))
    setfenv(chunk, env)
else
    chunk = assert(loadfile("JSON/dkjson.lua", "t", env))
end
local sandbox_json = assert(chunk())
assert(env.json == nil, "unexpected module global")
local sandbox = probe.run(sandbox_json, function() end)
assert(sandbox.failed == 0, "sandboxed JSON compatibility checks failed")
print("Restricted module load and compatibility: PASS")
