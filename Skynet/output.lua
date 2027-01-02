-- VO's native chat colors. Never let message text inject another color
-- escape or a new chat line.
return function(sink)
    local prefix = "\127FF7E00[Skynet]"
    local white, red = "\127FFFFFF", "\127FF0001"
    -- The prompt and the message use the same channel palette.
    local channels = {
        public = {label = "Public", color = "\127c8a2ff"},
        alliance = {label = "Alliance", color = "\12700ffff"},
    }
    local function clean(message)
        return (string.gsub(tostring(message), "[%z\1-\31\127]", " "))
    end
    local function write(color, message)
        sink(prefix .. color .. " " .. clean(message) .. white)
    end
    local function character_label(name, appearance, fallback)
        local info = type(appearance) == "table" and appearance or {}
        local tag = info.guild_tag
        local label = clean(name)
        if type(tag) == "string" and tag ~= "" and #tag <= 32
            and not string.find(tag, "[%z\1-\31\127%[%]]") then
            label = "[" .. tag .. "] " .. label
        end
        local hex = info.faction_color
        local color = type(hex) == "string" and string.match(hex, "^%x%x%x%x%x%x$")
            and "\127" .. string.upper(hex) or fallback or white
        return label, color
    end
    local function character(before, name, appearance, after)
        local label, color = character_label(name, appearance)
        before, after = clean(before or ""), clean(after or "")
        -- Only the guild tag and character name use the faction color.
        -- With no faction color, preserve ordinary white text.
        if color == white then
            write(white, before .. label .. after)
        else
            sink(prefix .. white .. " " .. before .. color .. label .. white ..
                after .. (after ~= "" and white or ""))
        end
    end
    -- Chat lines are channel messages, not Skynet status notices.
    -- The sender retains the native faction color (white if unknown).
    local function chat(channel, name, appearance, message)
        local style = channels[channel]
        if not style then return end
        local label, color = character_label(name, appearance)
        sink(style.color .. "[" .. style.label .. "] " .. color .. label
            .. style.color .. ": " .. clean(message) .. white)
    end
    local function chat_prompt(channel)
        local style = channels[channel]
        if style then return style.color .. style.label .. ":" end
    end
    return {
        info = function(message) write(white, message) end,
        error = function(message) write(red, message) end,
        character = character,
        character_label = character_label,
        chat = chat,
        chat_prompt = chat_prompt,
    }
end
