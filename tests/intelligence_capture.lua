-- Optional diagnostic export through the game's existing INI API.
-- Only an explicit named-view probe uses this. It never reads or writes
-- account settings, and each entry stays below the historical INI limit.
local section = "skynet_intelligence_probe"
local max_chunks, max_bytes = 32, 560
local views = {flight = true, system = true, universe = true, station = true}

return function(view, lines, read, write)
    if not views[view] then return nil, "Unknown capture view" end
    local chunks, chunk = {}, ""
    for _, line in ipairs(lines) do
        line = line:gsub("^Intelligence probe: ", "")
        -- This survey emits only structural text. Reject unexpected control
        -- characters and the record separator rather than storing them.
        if #line > max_bytes or line:find("[%z\1-\31\127|]") then
            return nil, "Invalid capture line"
        end
        local next_chunk = chunk == "" and line or chunk .. " | " .. line
        if #next_chunk > max_bytes then
            chunks[#chunks+1], chunk = chunk, line
        else
            chunk = next_chunk
        end
    end
    if chunk ~= "" then chunks[#chunks+1] = chunk end
    if #chunks == 0 or #chunks > max_chunks then return nil, "Capture size not supported" end

    local prefix = "skynet_intel_" .. view .. "_"
    local function save(key, value)
        local ok, result = pcall(write, section, key, value)
        if not ok or result == false then return false end
        local verified, stored = pcall(read, section, key, "")
        return verified and stored == value
    end
    local count_key = prefix .. "count"
    local ok, previous = pcall(read, section, count_key, "0")
    local previous_count = ok and tonumber(previous) or 0
    if previous_count < 0 or previous_count > max_chunks
        or previous_count ~= math.floor(previous_count) then previous_count = 0 end

    -- A count of zero marks an incomplete snapshot. Publish the real
    -- count only after all new chunks have been written and read back.
    if not save(count_key, "0") then return nil, "Could not initialize capture" end
    for i, value in ipairs(chunks) do
        if not save(prefix .. string.format("%02d", i), value) then
            return nil, "Could not verify capture chunk " .. tostring(i)
        end
    end
    for i = #chunks+1, previous_count do
        if not save(prefix .. string.format("%02d", i), "") then
            return nil, "Could not clear old capture chunk"
        end
    end
    if not save(count_key, tostring(#chunks)) then return nil, "Could not verify capture count" end
    return #chunks
end
