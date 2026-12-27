-- Test the actual command path without a game or a network connection.
local restricted = assert(dofile("tests/restricted_loader.lua"))
local registered
local messages = {}
local load, env = restricted({
    print = function(message)
        messages[#messages + 1] = tostring(message)
    end,
    RegisterUserCommand = function(name, callback)
        assert(name == "skynetjsontest" and type(callback) == "function")
        assert(registered == nil, "command registered twice")
        registered = callback
    end,
    -- VO reports a callable table; this unused table cannot open a socket.
    TCPSocket = {},
})
assert(rawget(env, "setmetatable") == nil and rawget(env, "getmetatable") == nil)
load("main.lua")
assert(registered, "evaluation command was not registered")
registered()
local output = table.concat(messages, "\n")
assert(output:find("Bundled TCP loads: PASS", 1, true), output)
assert(output:find("Lunajson load: PASS", 1, true), output)
assert(not output:find("undeclared variable", 1, true), output)
assert(output:match("JSON compatibility: %d+ passed, 0 failed"), output)
assert(output:match("JSON policy observations: 0 warnings / %d+ checks"), output)
print("Mock VO command, restricted module load and probe: PASS")
