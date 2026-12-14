-- netfix roster view `netfix.roster` (outer docs/DESIGN_UI.md section 3.1): which seats the players
-- see, which player number each seat shows and which seats make up "everyone".
--
-- On a dedicated host (switch `dedicated_host`) seat 0 is the server, not a player: it has no card,
-- number, colour, vote or chat name, and the first person is P1. The hidden seats come from
-- native.netfix.hidden_seats() (C++ core/netfix/roster.h, the same answer the engine seams use): the
-- host hides seat 0 when its own switch is on; a guest hides it when its host announced
-- dedicated_host on the netfix channel (native.netfix.announced). Nothing hidden = every answer is
-- upstream's (seat n is P(n + 1), everyone is everyone).
--
-- Upstream files ask through small seams (client/netfix/seams.toml, "roster"), via the global
-- _NetfixRoster; a seam falls back to upstream's own expression when the global is missing. The
-- global is set only when this process can take part in a dedicated session (local switch
-- dedicated_host, or channel for a guest); with those switches off nothing is defined.
--
-- Every function takes an optional `hidden` mask (tests pass one); without it the live mask is used.
local native = _IsaacLan
local netfix = native and native.netfix
local M = {}
local MAX = (native and native.max_players) or 10
M.MAX = MAX
-- Per-seat fields of the session status (src/runtime/session.cpp net_poll: name .. seat), moved to
-- their display positions by M.view. tests/netfix/test_netfix_wraps.py keeps this list complete.
M.SEAT_FIELDS = {
    "character",
    "choice",
    "ready",
    "random",
    "marks",
    "ping",
    "network",
    "sync",
    "eligible",
    "roomPeer",
}
-- Rules and challenges that would count the server as a player (UI survey rows 24, 25, 32); not
-- offered in a dedicated session (DESIGN_UI 3.3).
M.NOT_OFFERED_RULES = { lootRoll = true, autoTeleport = true }
M.NOT_OFFERED_CHALLENGES = { battle_royale = true }

function M.hidden()
    local fn = netfix and netfix.hidden_seats
    if type(fn) ~= "function" then
        return 0
    end
    local ok, value = pcall(fn)
    return (ok and math.type(value) == "integer") and value or 0
end
local function mask(hidden)
    if hidden == nil then
        return M.hidden()
    end
    return hidden
end

function M.shown(seat, hidden)
    return math.type(seat) == "integer"
        and seat >= 0
        and seat < MAX
        and (mask(hidden) >> seat) & 1 == 0
end

-- "Everyone": the shown seats of a seat mask (votes, the HUD's head count, the barrier, gathering).
function M.members(seats, hidden)
    return (seats or 0) & ~mask(hidden)
end

-- The player number a seat shows (P1 = 1); nil for a hidden or invalid seat.
function M.number(seat, hidden)
    hidden = mask(hidden)
    if not M.shown(seat, hidden) then
        return nil
    end
    local below = 0
    for other = 0, seat - 1 do
        below = below + ((hidden >> other) & 1)
    end
    return seat + 1 - below
end

-- The seat shown at position `index` (0 = P1); nil when there is none.
function M.seatAt(index, hidden)
    hidden = mask(hidden)
    if math.type(index) ~= "integer" or index < 0 then
        return nil
    end
    for seat = 0, MAX - 1 do
        if M.shown(seat, hidden) then
            if index == 0 then
                return seat
            end
            index = index - 1
        end
    end
    return nil
end

-- The seat that player number `n` (P1 = 1) names, as seat + 1 (upstream's core/party number); nil
-- when no shown seat has that number.
function M.seatNumber(n, hidden)
    local seat = math.type(n) == "integer" and M.seatAt(n - 1, hidden) or nil
    return seat and seat + 1 or nil
end

-- How many of the seats 0 .. players - 1 are shown.
function M.count(players, hidden)
    hidden = mask(hidden)
    local shown = 0
    for seat = 0, math.min(players or 0, MAX) - 1 do
        if M.shown(seat, hidden) then
            shown = shown + 1
        end
    end
    return shown
end

-- The session status as the players see it: the shown seats moved to positions 0, 1, ... (P1, P2,
-- ...) in every per-seat field, `players` the shown count, `slot` the local seat's position (-1 when
-- the local seat is hidden), `connected` and `pauseOwner` renumbered. Nothing hidden: the same table.
function M.view(status, hidden)
    hidden = mask(hidden)
    if hidden == 0 or type(status) ~= "table" then
        return status
    end
    local view = {}
    for key, value in pairs(status) do
        view[key] = value
    end
    local connected = 0
    for index = 0, MAX - 1 do
        local seat = M.seatAt(index, hidden)
        for _, field in ipairs(M.SEAT_FIELDS) do
            if seat then
                view[field .. index] = status[field .. seat]
            else
                view[field .. index] = nil
            end
        end
        if seat and ((status.connected or 0) >> seat) & 1 == 1 then
            connected = connected | (1 << index)
        end
    end
    view.players = M.count(status.players, hidden)
    view.connected = connected
    local slot = M.number(status.slot or 0, hidden)
    view.slot = slot and slot - 1 or -1
    local owner = status.pauseOwner and M.number(status.pauseOwner, hidden)
    view.pauseOwner = owner and owner - 1 or status.pauseOwner
    return view
end

-- The menu's seat cards (seam in presentation/menu.lua): the status, the number of cards and the
-- local card, all in display positions.
function M.menuView(status, count, localSlot, hidden)
    hidden = mask(hidden)
    if hidden == 0 then
        return status, count, localSlot
    end
    local view = M.view(status, hidden)
    return view, ((count or 0) > 0) and view.players or 0, view.slot
end

-- The rule definitions (native.net_room_options) a rules page offers.
function M.offeredRules(definitions, hidden)
    if mask(hidden) == 0 or type(definitions) ~= "table" then
        return definitions
    end
    local offered = {}
    for _, definition in ipairs(definitions) do
        if not M.NOT_OFFERED_RULES[definition.key] then
            offered[#offered + 1] = definition
        end
    end
    return offered
end

-- Room-option flags that must be off in a dedicated session.
function M.blockedRuleFlags(definitions, hidden)
    local flags = 0
    if mask(hidden) == 0 or type(definitions) ~= "table" then
        return flags
    end
    for _, definition in ipairs(definitions) do
        if M.NOT_OFFERED_RULES[definition.key] then
            flags = flags | (definition.flag or 0)
        end
    end
    return flags
end

-- Whether a challenge definition (native.net_challenges) is offered.
function M.offeredChallenge(definition, hidden)
    return mask(hidden) == 0
        or type(definition) ~= "table"
        or not M.NOT_OFFERED_CHALLENGES[definition.route]
end

if
    netfix
    and type(netfix.enabled) == "function"
    and (netfix.enabled("dedicated_host") or netfix.enabled("channel"))
then
    _G._NetfixRoster = M
end
return M
