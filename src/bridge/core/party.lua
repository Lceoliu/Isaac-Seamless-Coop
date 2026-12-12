-- The live capacity is checked against native.max_players in app/world.lua.
local party = { capacity = 10 }
function party.number(text)
    local value = tonumber(text)
    if
        math.type(value) == "integer"
        and tostring(value) == text
        and value >= 1
        and value <= party.capacity
    then
        -- netfix-seam:begin S79 roster: a typed player number names the seat the players see as it
        if rawget(_G, "_NetfixRoster") then
            return _NetfixRoster.seatNumber(value)
        end
        -- netfix-seam:end S79
        return value
    end
end
return party
