-- Test the actual command path without a game or a network connection.
local restricted = assert(dofile("tests/restricted_loader.lua"))
local registered = {}
local socket_api, sockets = dofile("tests/mock_tcp_socket.lua")()
local messages = {}
local load, env = restricted({
    print = function(message)
        messages[#messages + 1] = tostring(message)
    end,
    RegisterUserCommand = function(name, callback)
        assert(type(callback) == "function" and not registered[name])
        registered[name] = callback
    end,
    TCPSocket = socket_api,
    assert = assert,
    log_print = function(msg) messages[#messages+1] = msg end,
})
assert(rawget(env, "setmetatable") == nil and rawget(env, "getmetatable") == nil)
load("main.lua")
-- VO resolves relative plugin files while main.lua is loading, not
-- necessarily while a later slash command/socket callback is running.
env.dofile = function(path)
    error("plugin-relative dofile outside initialization: " .. path)
end
assert(registered.skynetjsontest and registered.skynetframetest and registered.skynetping and registered.skynetdisconnect)
assert(#sockets == 0, "plugin opened a socket at load time")
registered.skynetjsontest()
assert(#sockets == 0, "JSON probe opened a socket")
registered.skynetframetest()
assert(#sockets == 0, "framing probe opened a socket")
local output = table.concat(messages, "\n")
assert(output:find("Bundled TCP loads: PASS", 1, true), output)
assert(output:find("Lunajson load: PASS", 1, true), output)
assert(not output:find("undeclared variable", 1, true), output)
assert(output:match("JSON compatibility: %d+ passed, 0 failed"), output)
assert(output:match("JSON policy observations: 0 warnings / %d+ checks"), output)
assert(output:match("U32BE framing: %d+ passed, 0 failed"), output)
print("Mock VO command, restricted module load and probe: PASS")

registered.skynetping()
assert(#sockets == 1 and sockets[1].host == "127.0.0.1" and sockets[1].port == 6736)
registered.skynetping()
assert(#sockets == 1, "overlapping ping started another connection")
local first = sockets[1]
first:ready()
assert(table.concat(first.sent) == string.char(0,0,0,24) .. '{"action":"system.ping"}')
local pong = string.char(0,0,0,24) .. '{"action":"system.pong"}'
first:read(pong:sub(1,2))
first:read(pong:sub(3,10))
assert(first.disconnects == 0)
first:read(pong:sub(11))
assert(first.disconnects == 1)
assert(table.concat(messages, "\n"):find("system.pong received: PASS", 1, true))
registered.skynetping()
assert(#sockets == 2)
registered.skynetdisconnect()
assert(sockets[2].disconnects == 1, "cancel did not close the socket")
print("Mock VO command, local ping and cancel: PASS")
