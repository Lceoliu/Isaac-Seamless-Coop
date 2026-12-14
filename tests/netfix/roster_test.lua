-- Offline test of src/netfix/lua/roster.lua (outer docs/DESIGN_UI.md section 3.1) and of the upstream
-- code that asks it through seams: core/party.lua (S79) and runtime/restart.lua fed the host's
-- poll status (dedicated_host.lua item 7).
-- Usage: lua5.3 roster_test.lua <directory of src/netfix/lua> <directory of src/bridge>
local directory = assert(arg[1], "directory of the netfix Lua modules")
local bridge = assert(arg[2], "directory of upstream's bridge modules")

local failures = 0
local function expect(condition, what)
    if not condition then
        failures = failures + 1
        io.stderr:write("FAIL " .. what .. "\n")
    end
end

-- switches: the local netfix.ini; hidden: what native.netfix.hidden_seats answers (nil = missing).
local live = { hidden = 0 }
local function load(switches, withHidden)
    _G._NetfixRoster = nil
    _G._IsaacLan = {
        max_players = 8,
        netfix = {
            enabled = function(name)
                return switches[name] == true
            end,
            hidden_seats = withHidden ~= false and function()
                return live.hidden
            end or nil,
        },
    }
    return assert(loadfile(directory .. "/roster.lua"))()
end

local DEDICATED, ORDINARY = 1, 0
local SEAT_COUNTS = { 2, 3, 4, 5, 6, 7, 8 } -- 1 person + seat 0 ... 7 people + seat 0

-- The three answers. Ordinary host (nothing hidden) = upstream: seat n shows, as P(n + 1), and
-- "everyone" is every seat. Dedicated host: seat 0 does not show, seat n is P(n), everyone = guests.
do
    local R = load({ dedicated_host = true, channel = true })
    for _, seats in ipairs(SEAT_COUNTS) do
        local all = (1 << seats) - 1
        for seat = 0, seats - 1 do
            expect(R.shown(seat, ORDINARY), "ordinary: seat shown " .. seat)
            expect(R.number(seat, ORDINARY) == seat + 1, "ordinary: P(n+1) " .. seat)
            expect(R.seatAt(seat, ORDINARY) == seat, "ordinary: position = seat " .. seat)
        end
        expect(R.members(all, ORDINARY) == all, "ordinary: everyone, seats " .. seats)
        expect(R.count(seats, ORDINARY) == seats, "ordinary: count " .. seats)

        expect(not R.shown(0, DEDICATED), "dedicated: seat 0 hidden")
        expect(R.number(0, DEDICATED) == nil, "dedicated: seat 0 has no number")
        for seat = 1, seats - 1 do
            expect(R.shown(seat, DEDICATED), "dedicated: guest shown " .. seat)
            expect(R.number(seat, DEDICATED) == seat, "dedicated: P(n) " .. seat)
            expect(R.seatAt(seat - 1, DEDICATED) == seat, "dedicated: P(n) is seat n " .. seat)
            expect(R.seatNumber(seat, DEDICATED) == seat + 1, "dedicated: typed " .. seat .. "p")
        end
        expect(R.members(all, DEDICATED) == all & ~1, "dedicated: everyone = guests " .. seats)
        expect(R.count(seats, DEDICATED) == seats - 1, "dedicated: count " .. seats)
    end
    expect(R.seatAt(7, DEDICATED) == nil and R.seatNumber(8, DEDICATED) == nil, "at most 7 people")
    expect(R.seatNumber(8, ORDINARY) == 8, "ordinary: 8p is seat 7")
    expect(R.number(-1, ORDINARY) == nil and R.number(8, ORDINARY) == nil, "invalid seats")
    expect(R.members(nil, DEDICATED) == 0, "no mask")
end

-- The menu's view of a status (seam S74): cards, P numbers, the >4 list, the local card.
local function status(players, slot)
    local s = {
        phase = 2,
        players = players,
        slot = slot,
        connected = (1 << players) - 1,
        pauseOwner = 2,
        port = 31710,
        transport = "udp",
    }
    for seat = 0, 7 do
        s["choice" .. seat] = seat < players and 10 + seat or 0
        s["ready" .. seat] = seat < players and 1 or 0
        s["random" .. seat] = false
        s["character" .. seat] = seat < players and 20 + seat or 0
        s["ping" .. seat] = seat < players and seat * 10 or -1
        s["network" .. seat] = -1
        s["roomPeer" .. seat] = 8 - seat
        s["sync" .. seat] = -1
        s["eligible" .. seat] = seat < players
    end
    s.marks0 = { 1, 1 }
    return s
end
do
    local R = load({ channel = true })
    -- Ordinary: the same table, the same count and local card.
    local s = status(3, 1)
    local view, count, localSlot = R.menuView(s, 3, 1, ORDINARY)
    expect(view == s and count == 3 and localSlot == 1, "ordinary: menu view is upstream's")
    expect(R.view(s, ORDINARY) == s, "ordinary: view is the status")
    -- Dedicated, one person (seats 0-1): one card, P1 = seat 1, no seat-0 fields anywhere.
    s = status(2, 1)
    view, count, localSlot = R.menuView(s, 2, 1, DEDICATED)
    expect(count == 1 and localSlot == 0, "1 person: one card, it is P1 and mine")
    expect(
        view.choice0 == 11 and view.ready0 == 1 and view.character0 == 21,
        "1 person: P1 = seat 1"
    )
    expect(
        view.choice1 == 0 and view.ready1 == 0,
        "1 person: position 2 holds an empty seat's values"
    )
    expect(view.roomPeer0 == 7, "route follows the visible seat, not its connection order")
    expect(view.marks0 == nil, "1 person: seat 0's completion marks gone")
    expect(view.connected == 1 and view.players == 1, "1 person: connected / players renumbered")
    expect(view.port == 31710 and view.transport == "udp" and view.phase == 2, "other fields kept")
    expect(s.choice0 == 10 and s.players == 2, "the session status itself is untouched")
    -- Dedicated, four people + seat 0: four cards (the card layout, not the >4 list).
    s = status(5, 3)
    view, count, localSlot = R.menuView(s, 5, 3, DEDICATED)
    expect(count == 4 and not (count > 4), "4 people + server: card layout")
    expect(localSlot == 2, "4 people: seat 3 is P3")
    for index = 0, 3 do
        expect(view["choice" .. index] == 11 + index, "4 people: card " .. index)
        expect(view["eligible" .. index] == true, "4 people: eligible " .. index)
    end
    expect(view.choice4 == 0 and view.eligible4 == false, "4 people: position 5 is an empty seat")
    expect(view.choice7 == nil, "4 people: no seat behind the last position")
    expect(view.connected == 15, "4 people: connected")
    expect(view.pauseOwner == 1, "pause owner seat 2 is P2")
    -- Five to eight seats: the >4 list counts people only.
    for players = 6, 8 do
        s = status(players, players - 1)
        view, count, localSlot = R.menuView(s, players, players - 1, DEDICATED)
        expect(count == players - 1 and count > 4, players .. " seats: list of people")
        expect(localSlot == players - 2, players .. " seats: last seat is the last number")
        expect(view["choice" .. (players - 2)] == 10 + players - 1, players .. " seats: last card")
        expect(
            view["choice" .. (players - 1)] == (players < 8 and 0 or nil),
            players .. " seats: an empty seat (or nothing) after"
        )
        expect(view.choice7 == nil, players .. " seats: nothing behind position 7")
    end
    -- A disconnected guest keeps its card, shown as not connected.
    s = status(3, 1)
    s.connected = 1 | 2 -- seat 2 away
    view = R.view(s, DEDICATED)
    expect(view.connected == 1 and view.players == 2, "away guest: card kept, not online")
    -- No session yet (count 0): stays 0.
    view, count = R.menuView(status(2, 1), 0, 1, DEDICATED)
    expect(count == 0, "no session: no cards")
    -- The host's own process: its seat is hidden, no local card.
    view, count, localSlot = R.menuView(status(3, 0), 3, 0, DEDICATED)
    expect(localSlot == -1 and count == 2, "dedicated host itself: no local card")
end

-- Rules and challenges (DESIGN_UI 3.3).
do
    local R = load({ dedicated_host = true })
    local definitions = {
        { key = "friendlyFire", flag = 1 },
        { key = "sharedClearCharge", flag = 2 },
        { key = "lootRoll", flag = 4 },
        { key = "autoTeleport", flag = 8 + 16 },
    }
    local offered = R.offeredRules(definitions, DEDICATED)
    expect(#offered == 2 and offered[1].key == "friendlyFire", "dedicated: two rules offered")
    expect(R.offeredRules(definitions, ORDINARY) == definitions, "ordinary: every rule")
    expect(R.blockedRuleFlags(definitions, DEDICATED) == 4 + 8 + 16, "dedicated: blocked flags")
    expect(R.blockedRuleFlags(definitions, ORDINARY) == 0, "ordinary: nothing blocked")
    expect(not R.offeredChallenge({ route = "battle_royale" }, DEDICATED), "no battle royale")
    expect(R.offeredChallenge({ route = "mom" }, DEDICATED), "other challenges offered")
    expect(R.offeredChallenge({ route = "battle_royale" }, ORDINARY), "ordinary: battle royale")
    expect(R.offeredRules(nil, DEDICATED) == nil, "no definitions")
end

-- The global and the live mask: switches off = no global (every seam falls back to upstream).
do
    load({})
    expect(rawget(_G, "_NetfixRoster") == nil, "switches off: no global")
    load({ victim_hits = true })
    expect(rawget(_G, "_NetfixRoster") == nil, "no channel, no dedicated_host: no global")
    local R = load({ channel = true })
    expect(rawget(_G, "_NetfixRoster") == R, "guest with channel: global")
    live.hidden = 0
    expect(R.number(0) == 1 and R.members(7) == 7, "live, ordinary session: upstream")
    live.hidden = 1
    expect(R.number(1) == 1 and R.members(7) == 6 and not R.shown(0), "live, dedicated session")
    R = load({ dedicated_host = true }, false)
    expect(R.hidden() == 0 and R.number(0) == 1, "no native hidden_seats: nothing hidden")
    _G._IsaacLan.netfix.hidden_seats = function()
        error("boom")
    end
    expect(R.hidden() == 0, "a failing native: nothing hidden")
end

-- Upstream core/party.lua through seam S79: a typed player number names the seat it shows.
do
    local party = assert(loadfile(bridge .. "/core/party.lua"))()
    _G._NetfixRoster = nil
    expect(party.number("1") == 1 and party.number("8") == 8, "no roster: upstream numbers")
    load({ channel = true })
    live.hidden = 0
    expect(party.number("1") == 1 and party.number("8") == 8, "ordinary: upstream numbers")
    live.hidden = 1
    expect(party.number("1") == 2, "dedicated: 1p is seat 1")
    expect(party.number("7") == 8, "dedicated: 7p is seat 7")
    expect(party.number("8") == nil, "dedicated: there is no 8p")
    expect(party.number("0") == nil and party.number("x") == nil, "invalid stays invalid")
end

-- Upstream runtime/restart.lua with the host's status after dedicated_host's poll wrap: two people
-- vote 1/2, then 2/2 commits (UI survey row 16). Without the roster (upstream) seat 0 is a member
-- that never votes: 2/3 and no commit.
local function restartRound(stripSeat0)
    local restart = assert(loadfile(bridge .. "/runtime/restart.lua"))()
    local inbox, restarted, clock = {}, 0, 1000
    local service = restart({
        running = 3,
        now = function()
            return clock
        end,
        request = function()
            return false
        end,
        receive = function()
            local item = table.remove(inbox, 1)
            if item then
                return item[1], item[2]
            end
        end,
        send = function()
            return true
        end,
        restart = function()
            restarted = restarted + 1
            return true
        end,
    })
    local R = load({ dedicated_host = true })
    live.hidden = 1
    local function hostStatus()
        local s = { phase = 3, restarting = 0, runId = string.rep("a", 32), hosting = 1 }
        s.slot, s.players, s.connected = 0, 3, 7
        if stripSeat0 then
            s.connected = R.members(s.connected)
        end
        return s
    end
    local s = hostStatus()
    service.poll(s)
    local members = s.restartMembers
    local function vote(slot)
        -- A guest's vote message: kind 1, the run, the generation the host sent, the members mask.
        inbox[#inbox + 1] = { slot, string.pack(">Bc32I4I2I2", 1, s.runId, 1, members, 0) }
    end
    vote(1)
    s = hostStatus()
    service.poll(s)
    local first = { votes = s.restartVotes, members = s.restartMembers }
    vote(2)
    s = hostStatus()
    service.poll(s)
    return first, restarted
end
do
    local first, restarted = restartRound(true)
    local function popcount(x)
        local n = 0
        while x ~= 0 do
            n, x = n + (x & 1), x >> 1
        end
        return n
    end
    expect(
        popcount(first.votes) == 1 and popcount(first.members) == 2,
        "dedicated: first vote shows 1/2"
    )
    expect(restarted == 1, "dedicated: two people's votes restart the run")
    first, restarted = restartRound(false)
    expect(popcount(first.members) == 3, "upstream mask: 1/3")
    expect(restarted == 0, "upstream mask: seat 0 never votes, no restart")
end

if failures > 0 then
    io.stderr:write(failures .. " failure(s)\n")
    os.exit(1)
end
print("roster_test: OK")
