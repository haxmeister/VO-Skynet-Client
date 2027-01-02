-- Decode the text from VO's TARGET_SCANNED event. The old Flyboy
-- client used radar.GetRadarSelectionID(); the old Skynet2 parser
-- used Temperature, Minerals and named ore percentages.
local scan = {}
local names = {"Aquean", "Silicate", "Carbonic", "Ferric", "Ishik",
    "VanAzek", "Xithricite", "Lanthanic", "Denic", "Pyronic", "Apicene",
    "Pentric", "Heliocene", "Sammic"}
local known = {}
for _, name in ipairs(names) do known[name] = true end

local function valid_id(id)
    return type(id) == "number" and id >= 1 and id <= 2147483647
        and id == math.floor(id)
end

function scan.Parse(text)
    if type(text) ~= "string" or #text > 4096 then return nil, "Invalid scan text" end
    -- Ignore native color escapes, not arbitrary unknown lines.
    text = string.gsub(text, "\127%x%x%x%x%x%x", "")
    if not string.find(text, "Minerals", 1, true) then return nil, "Not a mineral scan" end
    -- A regular mineral scanner may omit the temperature line entirely.
    local ores, temperature, minerals, positive = {}, false, false, false
    for line in string.gmatch(text .. "\n", "([^\n]*)\n") do
        line = string.match(line, "^%s*(.-)%s*$")
        if line ~= "" then
            if not temperature and not minerals and string.match(line, "^Temperature:%s*%d+%.?%d*%s*K$") then
                temperature = true
            elseif not minerals and (line == "Minerals:" or line == "Minerals") then
                minerals = true
            elseif minerals then
                local name, value = string.match(line, "^(%a+)%s+Ore%s*:%s*(%d+%.?%d*)%s*%%$")
                if not name then name, value = string.match(line, "^(%a+)%s*:%s*(%d+%.?%d*)%s*%%$") end
                value = tonumber(value)
                if not name or not known[name] or ores[name] ~= nil or not value or value > 100 then
                    return nil, "Invalid or unknown ore line"
                end
                ores[name] = value
                if value > 0 then positive = true end
            else
                return nil, "Unexpected mineral scan text"
            end
        end
    end
    if not minerals or not positive then return nil, "No complete ore scan" end
    -- Do not round, normalize, or invent zeroes for absent ores.
    local parts = {}
    for _, name in ipairs(names) do
        if ores[name] ~= nil then parts[#parts + 1] = name .. ":" .. tostring(ores[name]) end
    end
    return ores, table.concat(parts, ",")
end

function scan.Capture(text, node, object, sector, selected_node, selected_object)
    local ores, signature = scan.Parse(text)
    if not ores then return nil, signature end
    -- The event's object ID, not the currently selected object alone,
    -- identifies the scan. Reject a disagreement instead of guessing.
    if not valid_id(sector) or not valid_id(object) or not valid_id(node)
        or node ~= selected_node or object ~= selected_object then
        return nil, "Scan target or sector not confirmed"
    end
    return {action = "asteroid.scan", sector = sector, object_id = object, ores = ores},
        tostring(sector) .. ":" .. tostring(object) .. ":" .. signature
end

return scan
