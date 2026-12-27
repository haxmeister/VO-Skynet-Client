-- Evaluation adapter. Modules are passed in by the plugin loader so
-- this file does not need require, package.path or metatables.
return function(newdecoder, newencoder)
    local decoder = newdecoder()
    local encoder = newencoder()
    local json = {
        version = "Lunajson 1.2.4 (VO port)",
        null = {},
    }

    -- Preserve JSON null and the library's array length marker [0].
    -- Callers must check the returned position for trailing data.
    function json.decode(text, pos, null)
        if null == nil then null = json.null end
        local ok, value, nextpos = pcall(decoder, text, pos or 1, null, true)
        if not ok then return nil, nil, tostring(value) end
        return value, nextpos, nil
    end

    function json.encode(value)
        return encoder(value, json.null)
    end

    return json
end
