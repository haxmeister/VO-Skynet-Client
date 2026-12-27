-- Test the command registration without a game or a network connection.
local registered
local messages = {}
local original_print = print
print = function(message)
    messages[#messages + 1] = tostring(message)
end
RegisterUserCommand = function(name, callback)
    assert(name == "skynetjsontest" and type(callback) == "function")
    assert(registered == nil, "command registered twice")
    registered = callback
end
TCPSocket = function()
    error("the evaluation must not open a socket")
end

dofile("main.lua")
assert(registered, "evaluation command was not registered")
registered()
local output = table.concat(messages, "\n")
assert(output:find("Bundled TCP loads: PASS", 1, true), output)
assert(output:find("dkjson load: PASS", 1, true), output)
assert(output:match("JSON compatibility: %d+ passed, 0 failed"), output)
original_print("Mock VO command registration, module load and probe: PASS")
