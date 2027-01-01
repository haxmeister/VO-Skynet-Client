-- Host-side simulation of the known restrictions in VO's Lua sandbox.
-- Neither setmetatable nor getmetatable is provided to evaluated modules.
-- loadfile/setfenv are used only by this standalone test helper.
return function(extra)
    local env = {
        _VERSION = _VERSION,
        pairs = pairs, ipairs = ipairs, type = type, tostring = tostring, tonumber = tonumber,
        error = error, pcall = pcall, select = select,
        math = math, string = string, table = table,
    }
    for k, v in pairs(extra or {}) do env[k] = v end
    -- VO raises an error on reads of undeclared globals, rather than
    -- returning nil. This metatable lives only in the host test harness;
    -- evaluated modules cannot access setmetatable or getmetatable.
    setmetatable(env, {
        __index = function(_, name)
            error("attempt to read from undeclared variable " .. tostring(name), 2)
        end,
    })
    local function run(path)
        local chunk
        if _VERSION == "Lua 5.1" then
            chunk = assert(loadfile(path))
            setfenv(chunk, env)
        else
            chunk = assert(loadfile(path, "t", env))
        end
        return chunk()
    end
    -- VO supplies dofile for plugin-relative paths.
    env.dofile = run
    return run, env
end
