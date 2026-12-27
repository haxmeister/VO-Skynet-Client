-- VO's native chat colors. Never let message text inject another color
-- escape or a new chat line.
return function(sink)
    local prefix = "\127FF7E00[Skynet]"
    local white, red = "\127FFFFFF", "\127FF0001"
    local function write(color, message)
        local clean = string.gsub(tostring(message), "[%z\1-\31\127]", " ")
        sink(prefix .. color .. " " .. clean .. white)
    end
    return {
        info = function(message) write(white, message) end,
        error = function(message) write(red, message) end,
    }
end
