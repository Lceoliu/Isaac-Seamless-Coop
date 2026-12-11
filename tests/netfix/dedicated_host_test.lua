-- Offline test of src/netfix/lua/dedicated_host.lua with stubbed game globals.
-- Usage: lua5.3 dedicated_host_test.lua <directory of src/netfix/lua>
local directory = assert(arg[1], "directory of the netfix Lua modules")

local failures = 0
local function expect(condition, what)
    if not condition then
        failures = failures + 1
        io.stderr:write("FAIL " .. what .. "\n")
    end
end

-- A fake world: seats -> players; the test moves the clock and the frame counter.
local world
local function player(seat)
    local p = {
        seat = seat,
        Visible = true,
        EntityCollisionClass = 4,
        ghost = false,
        dead = false,
        lives = 0,
        killed = 0,
        Position = { X = 320 + 20 * seat, Y = 380 },
    }
    function p:IsCoopGhost()
        return self.ghost
    end
    function p:IsDead()
        return self.dead
    end
    function p:GetExtraLives()
        return self.lives
    end
    function p:Kill()
        self.killed = self.killed + 1
    end
    function p:ToPlayer()
        return self
    end
    return p
end

local function stubs(switches)
    world = {
        time = 1000,
        frame = 0,
        players = { [0] = player(0), [1] = player(1) },
        sequences = { [1] = 10 },
        commands = {},
        exits = 0,
        polls = 0,
        status = { phase = 0, hosting = 1, players = 1, slot = 0 },
        room = 84,
        authority = 1,
        announced = {},
        log = {},
    }
    local callbacks = {}
    _G.Isaac = {
        AddCallback = function(_, id, fn, param)
            callbacks[id] = callbacks[id] or {}
            table.insert(callbacks[id], { fn = fn, param = param })
        end,
        DebugString = function(text)
            table.insert(world.log, text)
        end,
        GetTime = function()
            return world.time
        end,
        GetPlayer = function(index)
            return world.players[index]
        end,
    }
    _G.Game = function()
        return {
            GetFrameCount = function()
                return world.frame
            end,
            GetLevel = function()
                return {
                    GetCurrentRoomIndex = function()
                        return world.room
                    end,
                }
            end,
            GetNumPlayers = function()
                local n = 0
                while world.players[n] do
                    n = n + 1
                end
                return n
            end,
        }
    end
    _G.GetPtrHash = function(entity)
        return entity
    end
    _G.ModCallbacks = setmetatable({}, {
        __index = function(_, key)
            return key
        end,
    })
    _G.EntityType = { ENTITY_PLAYER = 1 }
    _G.EntityCollisionClass = { ENTCOLL_NONE = 0 }
    _G._IsaacLanCommand = function(action, value)
        table.insert(world.commands, { action, value })
    end
    local gateCalls = {}
    _G._IsaacLan = {
        max_players = 8,
        netfix = {
            enabled = function(name)
                return switches[name] == true
            end,
            -- native.netfix.announced: what the peer listed (a guest: its host)
            announced = function(name)
                return world.announced[name] == true
            end,
            sequence = function(slot)
                return world.sequences[slot]
            end,
        },
        net_phases = function()
            return { idle = 0, connecting = 1, lobby = 2, running = 3 }
        end,
        net_poll = function()
            world.polls = world.polls + 1
            return world.status
        end,
        net_gate = function(capture)
            gateCalls[#gateCalls + 1] = capture
            return true
        end,
        api_info = function()
            return { authority = world.authority, ready = 1 }
        end,
        rooms_heads = function()
            local heads = {}
            for seat in pairs(world.players) do
                heads[tostring(seat)] = seat
            end
            return heads
        end,
        net_engine_exit = function()
            world.exits = world.exits + 1
            return true
        end,
        -- presentation/audio.lua captureSound: the sound events of one view, and loop levels
        sound_events = function()
            return world.sounds or "", "levels"
        end,
    }
    return callbacks, gateCalls
end
-- enabled: true = a server (dedicated_host and channel), false = nothing, or a table of switches
local function load(enabled, prepare)
    if type(enabled) ~= "table" then
        enabled = enabled and { dedicated_host = true, channel = true } or {}
    end
    local callbacks, gateCalls = stubs(enabled)
    if prepare then
        prepare()
    end
    local native = { poll = _IsaacLan.net_poll, gate = _IsaacLan.net_gate }
    local module = assert(loadfile(directory .. "/dedicated_host.lua"))()
    return module, callbacks, gateCalls, native
end
local function fire(callbacks, id, ...)
    local results = {}
    for _, entry in ipairs(callbacks[id] or {}) do
        results[#results + 1] = entry.fn(nil, ...)
    end
    return table.unpack(results)
end

-- Off: nothing registered, nothing wrapped, nothing exported.
do
    _G._NetfixMenuExtra = nil
    local module, callbacks, _, native = load(false)
    expect(next(callbacks) == nil, "off: no callback")
    expect(
        _IsaacLan.net_poll == native.poll and _IsaacLan.net_gate == native.gate,
        "off: natives untouched"
    )
    expect(module.silent == nil and module.lobbyAction == nil, "off: nothing exported")
    expect(rawget(_G, "_NetfixMenuExtra") == nil, "off: no menu hook")
end

-- A stock guest (channel only): the game-end check and item 10's callbacks, nothing wrapped; it acts
-- only when the host announced dedicated_host, and then only after a game over.
do
    local module, guestCallbacks, _, native = load({ channel = true })
    local count = 0
    local allowed = {
        MC_POST_GAME_END = true,
        MC_POST_NEW_ROOM = true,
        MC_POST_NEW_LEVEL = true,
        MC_POST_GAME_STARTED = true,
        MC_POST_PLAYER_INIT = true,
        MC_POST_RENDER = true,
    }
    for id, list in pairs(guestCallbacks) do
        count = count + #list
        expect(allowed[id], "stock guest: game-end check and item 10 only, got " .. id)
    end
    expect(count == 6, "stock guest: six callbacks")
    expect(module.GUEST_ROLE and not module.HOST_ROLE, "stock guest: guest role only")
    expect(
        _IsaacLan.net_poll == native.poll and _IsaacLan.net_gate == native.gate,
        "stock guest: natives untouched at load"
    )
    world.status = { phase = 3, hosting = 0, players = 2, slot = 1 }
    fire(guestCallbacks, "MC_POST_GAME_END", true)
    expect(_IsaacLan.net_poll == native.poll, "guest of an ordinary host: nothing installed")
    world.announced.dedicated_host = true
    fire(guestCallbacks, "MC_POST_GAME_END", false)
    expect(_IsaacLan.net_poll == native.poll, "guest of a dedicated host: a victory plays out")
    fire(guestCallbacks, "MC_POST_GAME_END", true)
    expect(_IsaacLan.net_poll ~= native.poll, "guest of a dedicated host: leaving armed")
    world.time = world.time + 4000
    _IsaacLan.net_poll()
    expect(world.exits == 0, "stock guest: death screen shown first")
    world.time = world.time + 1001
    _IsaacLan.net_poll()
    expect(world.exits == 1, "stock guest: leaves the death screen")
    expect(_IsaacLan.net_poll == native.poll, "stock guest: wrap removed after leaving")
end
-- A player with the switch off hosting an ordinary session: announced() is false on a host, so
-- nothing happens (upstream behaviour).
do
    local _, hostCallbacks, _, native = load({ channel = true })
    world.status = { phase = 3, hosting = 1, players = 2, slot = 0 }
    fire(hostCallbacks, "MC_POST_GAME_END", true)
    world.time = world.time + 10000
    _IsaacLan.net_poll()
    expect(world.exits == 0 and _IsaacLan.net_poll == native.poll, "switch off hosting: upstream")
end
-- No channel and no switch: nothing at all.
do
    local module, noneCallbacks = load({ dedicated_host = false })
    expect(next(noneCallbacks) == nil and module.lobbyAction == nil, "no channel: nothing")
end
-- A server whose upstream renamed a wrapped native: the host role is off, nothing wrapped.
do
    local module, serverCallbacks, _, native = load({ dedicated_host = true }, function()
        _IsaacLan.net_gate = nil
    end)
    expect(not module.HOST_ROLE, "missing net_gate: host role off")
    expect(next(serverCallbacks) == nil, "missing net_gate, no channel: nothing registered")
    expect(_IsaacLan.net_poll == native.poll, "missing net_gate: net_poll not wrapped")
    local logged = false
    for _, line in ipairs(world.log) do
        logged = logged or line:find("DISABLED missing=net_gate", 1, true) ~= nil
    end
    expect(logged, "missing net_gate: DISABLED logged")
end

local M, callbacks, gateCalls = load(true)

-- Pure decisions.
expect(not M.silent(nil, 5000), "silent: no input yet")
expect(not M.silent(1000, 1000 + M.SILENT_MS), "silent: exactly the limit is not silent")
expect(M.silent(1000, 1001 + M.SILENT_MS), "silent: past the limit")
do
    local seats = {
        [0] = { frame = 100, ghost = true },
        [1] = { frame = 100, ghost = true },
        [2] = { frame = 100, dead = true, lives = 1 },
        [3] = { frame = 10, ghost = true }, -- not connected (bit 3 clear below)
    }
    local guests, down = M.guestsDown(seats, 1 | 2 | 4)
    expect(
        guests == 2 and down == 1,
        "guestsDown: seat 0 and seats out of the mask ignored, extra life is not down"
    )
    seats[2].lives = 0
    guests, down = M.guestsDown(seats, 1 | 2 | 4)
    expect(guests == 2 and down == 2, "guestsDown: dead without lives is down")
    seats[2] = { frame = 40 } -- alive at its newest update, however old
    guests, down = M.guestsDown(seats, 1 | 2 | 4)
    expect(guests == 2 and down == 1, "guestsDown: an old update keeps its state")
    guests, down = M.guestsDown(seats, 1 | 2 | 4 | 16)
    expect(guests == 3 and down == 1, "guestsDown: a connected guest never seen counts as alive")
    guests, down = M.guestsDown(seats, 1)
    expect(guests == 0 and down == 0, "guestsDown: no guest connected")
    expect(M.guestsDown(seats, nil) == 0, "guestsDown: no mask, no guest")
end
expect(
    M.startSettings({ players = 3, choice0 = 0, choice1 = 5, choice2 = 2 }) == "RANDOM:0:0:5:2",
    "startSettings: seed, difficulty, each seat's choice"
)
do
    local lobby = { polls = 1 }
    expect(
        M.lobbyAction({ players = 1, ready0 = 0 }, lobby) == "choose",
        "lobby: choose while not ready"
    )
    lobby.chose = 1
    lobby.polls = 2
    expect(
        M.lobbyAction({ players = 1, ready0 = 0 }, lobby) == nil,
        "lobby: choose is rate limited"
    )
    expect(M.lobbyAction({ players = 1, ready0 = 1 }, lobby) == nil, "lobby: alone, no start")
    expect(
        M.lobbyAction({ players = 2, ready0 = 1, ready1 = 0 }, lobby) == nil,
        "lobby: guest not ready"
    )
    local everyone = { players = 2, ready0 = 1, ready1 = 1, choice1 = 3 }
    expect(M.lobbyAction(everyone, lobby) == nil, "lobby: everyone ready, settling first")
    lobby.polls = lobby.polls + M.START_SETTLE - 1
    expect(M.lobbyAction(everyone, lobby) == nil, "lobby: still settling")
    lobby.polls = lobby.polls + 1
    local action, value = M.lobbyAction(everyone, lobby)
    expect(
        action == "start" and value == "RANDOM:0:0:3",
        "lobby: everyone ready starts after settling"
    )
    expect(
        M.lobbyAction({ players = 2, ready0 = 1, ready1 = 0 }, lobby) == nil
            and lobby.readySince == nil,
        "lobby: a guest no longer ready resets the settling"
    )
    lobby.started = lobby.polls
    lobby.polls = lobby.polls + 1
    lobby.readySince = 0
    expect(
        M.lobbyAction({ players = 2, ready0 = 1, ready1 = 1 }, lobby) == nil,
        "lobby: start not repeated at once"
    )
end

do
    local lobby = { polls = 1 }
    local ready = { players = 2, ready0 = 1, ready1 = 1 }
    expect(M.lobbyAction(ready, lobby, 3) == nil, "lobby: waits for the minimum number of seats")
    ready.players, ready.ready2 = 3, 1
    expect(M.lobbyAction(ready, lobby, 3) == nil, "lobby: minimum in, settling")
    lobby.polls = lobby.polls + M.START_SETTLE
    expect(M.lobbyAction(ready, lobby, 3) == "start", "lobby: starts once the minimum is in")
    expect(
        M.lobbyAction({ players = 2, ready0 = 1, ready1 = 1 }, lobby, 1) == "start",
        "lobby: minimum at least 2"
    )
end

-- Lobby automation through the poll wrapper: the command is issued on the next poll.
world.status = { phase = 2, hosting = 1, players = 1, slot = 0, ready0 = 0 }
_IsaacLan.net_poll()
expect(#world.commands == 0, "poll: nothing issued inside the poll that decided it")
_IsaacLan.net_poll()
expect(
    world.commands[1] and world.commands[1][1] == "choose",
    "poll: choose issued on the next poll"
)
world.status =
    { phase = 2, hosting = 1, players = 2, slot = 0, ready0 = 1, ready1 = 1, choice1 = 1 }
for _ = 1, M.START_SETTLE + 2 do
    _IsaacLan.net_poll()
end
local last = world.commands[#world.commands]
expect(
    last and last[1] == "start" and last[2] == "RANDOM:0:0:1",
    "poll: start once everyone is ready"
)
-- A guest process (hosting = 0) is left alone.
do
    local before = #world.commands
    world.status = { phase = 2, hosting = 0, players = 2, slot = 1, ready0 = 0 }
    _IsaacLan.net_poll()
    _IsaacLan.net_poll()
    expect(#world.commands == before, "poll: a guest issues nothing")
end

-- Neutral input on the host only.
world.status = { phase = 3, hosting = 1, players = 2, slot = 0, connected = 3 }
_IsaacLan.net_poll()
_IsaacLan.net_gate(function()
    return "\1\2\3"
end)
local capture = gateCalls[#gateCalls]
expect(capture() == "\0\0\0", "gate: host input replaced by zero bytes of the same length")
world.status = { phase = 3, hosting = 0, players = 2, slot = 1 }
_IsaacLan.net_poll()
expect(capture() == "\1\2\3", "gate: guest input untouched")
world.status = { phase = 3, hosting = 1, players = 2, slot = 0, connected = 3 }
_IsaacLan.net_poll()

-- Seat 0 is a spectator; the run ends when every guest is down for END_FRAMES.
local seat0, seat1 = world.players[0], world.players[1]
local function step()
    world.frame = world.frame + 1
    fire(callbacks, "MC_POST_PEFFECT_UPDATE", seat1)
    fire(callbacks, "MC_POST_PEFFECT_UPDATE", seat0)
end
step()
expect(
    seat0.Visible == false and seat0.EntityCollisionClass == 0,
    "seat 0: invisible, no collision"
)
expect(seat1.Visible == true, "guest: untouched")
expect(fire(callbacks, "MC_ENTITY_TAKE_DMG", seat0) == false, "seat 0: damage cancelled")
expect(fire(callbacks, "MC_ENTITY_TAKE_DMG", seat1) == nil, "guest: damage allowed")
seat1.ghost = true
for _ = 1, M.END_FRAMES - 1 do
    step()
end
expect(seat0.killed == 0, "run end: not before END_FRAMES")
seat1.ghost = false
step()
seat1.ghost = true
for _ = 1, M.END_FRAMES - 1 do
    step()
end
expect(seat0.killed == 0, "run end: a guest back alive restarts the count")
step()
expect(seat0.killed == 1, "run end: seat 0 killed once every guest was down for END_FRAMES")
step()
expect(seat0.killed == 1, "run end: only once")
expect(fire(callbacks, "MC_ENTITY_TAKE_DMG", seat0) == nil, "run end: seat 0 may take its death")
-- No guest connected: no run end (the empty-run grace, item 6, handles that).
fire(callbacks, "MC_POST_GAME_STARTED")
seat1.ghost = false
world.status.connected = 1
_IsaacLan.net_poll()
world.frame = world.frame + 1000
for _ = 1, M.END_FRAMES + 5 do
    world.frame = world.frame + 1
    fire(callbacks, "MC_POST_PEFFECT_UPDATE", seat0)
end
expect(seat0.killed == 1, "run end: never without a connected guest")
world.status.connected = 3
_IsaacLan.net_poll()

-- A silent guest takes no damage; it is protected again as soon as input stops again.
world.sequences[1] = 11
_IsaacLan.net_poll()
world.time = world.time + M.SILENT_MS + 1
_IsaacLan.net_poll()
expect(fire(callbacks, "MC_ENTITY_TAKE_DMG", seat1) == false, "silent guest: damage cancelled")
world.sequences[1] = 12
_IsaacLan.net_poll()
expect(fire(callbacks, "MC_ENTITY_TAKE_DMG", seat1) == nil, "guest back: damage allowed again")
expect((M.counters.silent or 0) == 1, "silent counted once")

-- After a game end the host leaves its ending after the delay, once.
fire(callbacks, "MC_POST_GAME_END", true)
_IsaacLan.net_poll()
expect(world.exits == 0, "ending: not at once")
world.time = world.time + 3001
_IsaacLan.net_poll()
expect(world.exits == 1, "ending: exit requested after the delay")
world.time = world.time + 5000
_IsaacLan.net_poll()
expect(world.exits == 1, "ending: requested once")

-- A guest process never acts on its players.
world.authority = 0
world.status = { phase = 3, hosting = 0, players = 2, slot = 1 }
_IsaacLan.net_poll()
fire(callbacks, "MC_POST_GAME_STARTED")
seat0.Visible = true
step()
expect(seat0.Visible == true, "guest process: seat 0 untouched")
expect(fire(callbacks, "MC_ENTITY_TAKE_DMG", seat0) == nil, "guest process: no damage cancelled")

-- A guest of a dedicated host leaves its death screen after a delay; of an ordinary host it does not.
do
    fire(callbacks, "MC_POST_GAME_STARTED")
    world.status = { phase = 3, hosting = 0, players = 2, slot = 1 }
    _IsaacLan.net_poll()
    local exits = world.exits
    world.announced.dedicated_host = nil
    fire(callbacks, "MC_POST_GAME_END", true)
    world.time = world.time + 6000
    _IsaacLan.net_poll()
    expect(world.exits == exits, "guest of an ordinary host: no exit")
    world.announced.dedicated_host = true
    fire(callbacks, "MC_POST_GAME_END", false)
    world.time = world.time + 6000
    _IsaacLan.net_poll()
    expect(world.exits == exits, "guest: a victory ending plays out")
    fire(callbacks, "MC_POST_GAME_END", true)
    world.time = world.time + 4000
    _IsaacLan.net_poll()
    expect(world.exits == exits, "guest: death screen shown first")
    world.time = world.time + 1001
    _IsaacLan.net_poll()
    expect(world.exits == exits + 1, "guest of a dedicated host: leaves the death screen")
end

-- Lobby auto-start countdown (v1.1): starts once >= 1 guest is ready while other seats are not,
-- cancels if no guest stays ready, brings unready seats in with their previous/chosen character
-- (or default 0), and broadcasts / renders the remaining seconds (kind 0x80).
do
    expect(
        M.decodeCountdown(M.encodeCountdown(20)) == 20
            and M.decodeCountdown(M.encodeCountdown(0)) == 0
            and M.decodeCountdown("x") == nil,
        "countdown codec"
    )
    expect(
        M.countdownLine(true, 15) == "15 秒后自动开局"
            and M.countdownLine(false, 15) == "Auto-start in 15s"
            and M.countdownLine(true, 0) == nil,
        "countdown line by language"
    )
    local lobby = { polls = 10 }
    -- Two guests: seat 1 ready (choice 4), seat 2 unready (previous character 7), seat 3 unready (first lobby, nil -> 0).
    local partial =
        { players = 4, ready0 = 1, ready1 = 1, ready2 = 0, ready3 = 0, choice1 = 4, choice2 = 7 }
    local action, value, seconds = M.lobbyAction(partial, lobby, 2, 1000)
    expect(action == nil and seconds == 20, "countdown: starts at 20s when one guest is ready")
    action, value, seconds = M.lobbyAction(partial, lobby, 2, 5200)
    expect(action == nil and seconds == 16, "countdown: ceil of remaining seconds")
    -- Ready guest cancels ready -> countdown resets.
    partial.ready1 = 0
    action, value, seconds = M.lobbyAction(partial, lobby, 2, 6000)
    expect(
        action == nil and seconds == 0 and lobby.countdownSince == nil,
        "countdown: cancelled when no guest is ready"
    )
    -- Guest readies again at 10000 ms, then countdown expires at 30000 ms -> starts with all seats!
    partial.ready1 = 1
    action, value, seconds = M.lobbyAction(partial, lobby, 2, 10000)
    expect(action == nil and seconds == 20, "countdown: fresh 20s after re-ready")
    action, value, seconds = M.lobbyAction(partial, lobby, 2, 10000 + M.COUNTDOWN_MS - 1)
    expect(action == nil and seconds == 1, "countdown: 1s left just before expiry")
    action, value, seconds = M.lobbyAction(partial, lobby, 2, 10000 + M.COUNTDOWN_MS)
    expect(
        action == "start" and value == "RANDOM:0:0:4:7:0" and seconds == 0,
        "countdown: brings unready seats with previous choice or default 0"
    )
    -- Unready guest leaves during countdown -> remaining seats all ready -> switches to START_SETTLE.
    local leaveLobby = { polls = 1 }
    M.lobbyAction(
        { players = 3, ready0 = 1, ready1 = 1, ready2 = 0, choice1 = 2 },
        leaveLobby,
        2,
        1000
    )
    expect(leaveLobby.countdownSince == 1000, "countdown: active before unready guest leaves")
    action, _, seconds =
        M.lobbyAction({ players = 2, ready0 = 1, ready1 = 1, choice1 = 2 }, leaveLobby, 2, 2000)
    expect(
        action == nil
            and seconds == 0
            and leaveLobby.countdownSince == nil
            and leaveLobby.readySince == 1,
        "countdown: unready guest leaving switches to normal ready settle"
    )
end

-- A seat joining while the countdown runs: at least JOIN_FLOOR_MS left, never more than
-- COUNTDOWN_MS, never less than what was left.
do
    expect(M.JOIN_FLOOR_MS == 10000 and M.COUNTDOWN_MS == 20000, "join floor 10 s of 20 s")
    -- Seat 1 ready, seat 2 unready: countdown from t = 0.
    local function running(leftMs)
        local lobby = { polls = 10 }
        local two = { players = 3, ready0 = 1, ready1 = 1, ready2 = 0, choice1 = 4 }
        local _, _, seconds = M.lobbyAction(two, lobby, 2, 0)
        assert(seconds == 20)
        local at = M.COUNTDOWN_MS - leftMs
        _, _, seconds = M.lobbyAction(two, lobby, 2, at - 1) -- no join yet
        local three = { players = 4, ready0 = 1, ready1 = 1, ready2 = 0, ready3 = 0, choice1 = 4 }
        local action
        action, _, seconds = M.lobbyAction(three, lobby, 2, at)
        return lobby, action, seconds, at, three
    end
    local lobby, action, seconds, at, three = running(19000)
    expect(
        action == nil and seconds == 19 and lobby.countdownSince == 0 and not lobby.joinFloors,
        "join at 19 s left: unchanged (19 s)"
    )
    lobby, action, seconds, at, three = running(5000)
    expect(
        action == nil and seconds == 10 and lobby.joinFloors == 1,
        "join at 5 s left: back to 10 s"
    )
    _, _, seconds = M.lobbyAction(three, lobby, 2, at + 4000)
    expect(seconds == 6, "after the join it counts down from 10 s")
    action = M.lobbyAction(three, lobby, 2, at + 10000)
    expect(action == "start", "starts 10 s after the join")
    lobby, action, seconds, at, three = running(500)
    expect(action == nil and seconds == 10, "join at 0.5 s left: 10 s, no start")
    _, _, seconds = M.lobbyAction(three, lobby, 2, at + 9999)
    expect(seconds == 1, "join at 0.5 s left: 1 s before the new start")
    expect(M.lobbyAction(three, lobby, 2, at + 10000) == "start", "join at 0.5 s: starts at 10 s")
    -- Expired at the previous poll (start already issued): a join in the next poll, at 0 s.
    do
        local expired = { polls = 10 }
        local two = { players = 3, ready0 = 1, ready1 = 1, ready2 = 0 }
        M.lobbyAction(two, expired, 2, 0)
        local first = M.lobbyAction(two, expired, 2, M.COUNTDOWN_MS)
        expired.started = expired.polls
        expired.polls = expired.polls + 1
        local three = { players = 4, ready0 = 1, ready1 = 1, ready2 = 0, ready3 = 0 }
        local again, _, left = M.lobbyAction(three, expired, 2, M.COUNTDOWN_MS + 16)
        expect(
            first == "start" and again == nil and left == 10,
            "join just after expiry (0 s): 10 s more, the start is not repeated at once"
        )
        expired.polls = expired.polls + M.START_RETRY
        expect(
            M.lobbyAction(three, expired, 2, M.COUNTDOWN_MS + 16 + 10000) == "start",
            "then starts with the new seat"
        )
    end
    -- No countdown running (everyone ready): a join starts the normal countdown at 20 s.
    do
        local settled = { polls = 1 }
        M.lobbyAction({ players = 2, ready0 = 1, ready1 = 1 }, settled, 2, 0)
        local _, _, left =
            M.lobbyAction({ players = 3, ready0 = 1, ready1 = 1, ready2 = 0 }, settled, 2, 100)
        expect(left == 20 and not settled.joinFloors, "join with no countdown: a fresh 20 s")
    end
    -- A leave is not a join.
    do
        local leave = { polls = 1 }
        local four = { players = 4, ready0 = 1, ready1 = 1, ready2 = 0, ready3 = 0 }
        M.lobbyAction(four, leave, 2, 0)
        local _, _, left =
            M.lobbyAction({ players = 3, ready0 = 1, ready1 = 1, ready2 = 0 }, leave, 2, 15000)
        expect(left == 5, "a seat leaving does not move the countdown")
    end
end

-- Empty run: the pure decision.
do
    local grace = 15000
    local state, event = M.emptyRun(nil, 7, 1000, grace)
    expect(state == nil and event == nil, "empty run: guests connected, nothing")
    state, event = M.emptyRun(nil, 1, 1000, grace)
    expect(state and state.since == 1000 and event == "start", "empty run: grace starts")
    state, event = M.emptyRun(state, 1, 15999, grace)
    expect(event == nil and not state.expired, "empty run: within the grace")
    local back
    back, event = M.emptyRun(state, 3, 6000, grace)
    expect(back == nil and event == "cancel", "empty run: a guest back cancels the grace")
    state = M.emptyRun(nil, 1, 20000, grace)
    state, event = M.emptyRun(state, 1, 35000, grace)
    expect(event == "expire" and state.expired, "empty run: expires at the grace")
    local again
    again, event = M.emptyRun(state, 1, 40000, grace)
    expect(again == state and event == nil, "empty run: expires once")
    again, event = M.emptyRun(state, 3, 41000, grace)
    expect(again == state and event == nil, "empty run: a guest after the expiry changes nothing")
    expect(
        M.EMPTY_RUN_GRACE_MS == 120000
            and M.emptyRunGrace(nil) == 120000
            and M.emptyRunGrace("15000") == 15000
            and M.emptyRunGrace(0) == 120000
            and M.emptyRunGrace("x") == 120000,
        "empty run: grace default 120 s, global override"
    )
end

-- Empty run through the poll wrapper and seat 0's update: grace start, a return, expiry, run end.
do
    local _, emptyCallbacks = load(true)
    _G._NetfixDedicatedEmptyRunGraceMs = 15000
    local s0, s1 = world.players[0], world.players[1]
    local function frameStep()
        world.frame = world.frame + 1
        fire(emptyCallbacks, "MC_POST_PEFFECT_UPDATE", s1)
        fire(emptyCallbacks, "MC_POST_PEFFECT_UPDATE", s0)
    end
    local function logged(pattern)
        local n = 0
        for _, line in ipairs(world.log) do
            if line:find(pattern, 1, true) then
                n = n + 1
            end
        end
        return n
    end
    world.time = 100000
    world.status = { phase = 3, hosting = 1, players = 2, slot = 0, connected = 3 }
    _IsaacLan.net_poll()
    frameStep()
    world.status.connected = 1 -- the guest is gone
    _IsaacLan.net_poll()
    expect(logged("EMPTY_RUN grace_started grace_ms=15000") == 1, "empty: grace start logged")
    world.time = world.time + 5000
    world.status.connected = 3 -- back at 5 s
    _IsaacLan.net_poll()
    expect(logged("EMPTY_RUN grace_cancelled after_ms=5000") == 1, "empty: return logged")
    world.time = world.time + 20000
    _IsaacLan.net_poll()
    frameStep()
    expect(s0.killed == 0, "empty: the run goes on after the return")
    world.status.connected = 1 -- gone again
    _IsaacLan.net_poll()
    world.time = world.time + 14999
    _IsaacLan.net_poll()
    frameStep()
    expect(s0.killed == 0 and logged("grace_expired") == 0, "empty: not before the grace")
    world.time = world.time + 1
    _IsaacLan.net_poll()
    expect(logged("EMPTY_RUN grace_expired after_ms=15000") == 1, "empty: expiry logged")
    frameStep()
    expect(s0.killed == 1 and logged("RUN_END empty") == 1, "empty: seat 0 killed: game over")
    world.time = world.time + 1000
    _IsaacLan.net_poll()
    frameStep()
    expect(s0.killed == 1 and logged("grace_expired") == 1, "empty: ends once")
    -- The existing path takes over: the ending is left after EXIT_DELAY_MS.
    local exits = world.exits
    fire(emptyCallbacks, "MC_POST_GAME_END", true)
    world.time = world.time + 3001
    _IsaacLan.net_poll()
    expect(world.exits == exits + 1, "empty: the host leaves its ending (back to the lobby)")
    -- A new run starts clean.
    fire(emptyCallbacks, "MC_POST_GAME_STARTED")
    s0.killed = 0
    world.status = { phase = 3, hosting = 1, players = 2, slot = 0, connected = 3 }
    _IsaacLan.net_poll()
    frameStep()
    expect(s0.killed == 0, "empty: a new run with a guest is not ended")
    _G._NetfixDedicatedEmptyRunGraceMs = nil
end

-- End-to-end countdown broadcast (host -> guest kind 0x80) and menu hook (_NetfixMenuExtra).
do
    local sent, handlers = {}, {}
    local hostMod = load(true, function()
        _G.KColor = function(...)
            return { ... }
        end
        _IsaacLan.netfix.send = function(seat, kind, payload, reliable)
            sent[#sent + 1] = { seat, kind, payload, reliable }
            return true
        end
        _G._IsaacLanStatus = function()
            return world.status
        end
    end)
    world.time = 5000
    world.status = {
        phase = 2,
        hosting = 1,
        players = 3,
        slot = 0,
        ready0 = 1,
        ready1 = 1,
        ready2 = 0,
        choice1 = 3,
        choice2 = 6,
    }
    _IsaacLan.net_poll()
    expect(
        #sent == 2
            and sent[1][1] == 1
            and sent[2][1] == 2
            and sent[1][2] == hostMod.COUNTDOWN_KIND
            and sent[1][4] == true,
        "countdown broadcast: sent reliably to every guest seat"
    )
    local drawn = {}
    _NetfixMenuExtra(function(text, x, y, size)
        drawn[#drawn + 1] = { text, x, y, size }
    end, true)
    expect(
        #drawn == 1 and drawn[1][1] == "20 秒后自动开局",
        "host menu: draws Chinese countdown"
    )

    -- Stock guest receives 0x80 and draws it only when the host announced dedicated_host.
    local inbox = { { 0, hostMod.COUNTDOWN_KIND, sent[1][3], true } }
    load({ channel = true }, function()
        _G.KColor = function(...)
            return { ... }
        end
        _IsaacLan.netfix.on = function(kind, fn)
            handlers[kind] = fn
        end
        _IsaacLan.netfix.dispatch = function()
            while #inbox > 0 do
                local m = table.remove(inbox, 1)
                if handlers[m[2]] then
                    handlers[m[2]](m[1], m[3], m[4], m[2])
                end
            end
        end
        _G._IsaacLanStatus = function()
            return world.status
        end
    end)
    world.status = { phase = 2, hosting = 0, players = 3, slot = 2 }
    world.announced.dedicated_host = true
    drawn = {}
    _NetfixMenuExtra(function(text)
        drawn[#drawn + 1] = text
    end, false)
    expect(#drawn == 1 and drawn[1] == "Auto-start in 20s", "guest menu: draws English countdown")
    table.insert(inbox, { 0, hostMod.COUNTDOWN_KIND, hostMod.encodeCountdown(0), true })
    drawn = {}
    _NetfixMenuExtra(function(text)
        drawn[#drawn + 1] = text
    end, false)
    expect(#drawn == 0, "guest menu: hides countdown when cleared")
end

-- A join during the countdown: every guest, the new seat included, is sent the corrected number.
do
    local sent = {}
    local hostMod = load(true, function()
        _IsaacLan.netfix.send = function(seat, kind, payload)
            sent[#sent + 1] = { seat = seat, kind = kind, seconds = M.decodeCountdown(payload) }
            return true
        end
    end)
    local function lastTo(seat)
        local value
        for _, m in ipairs(sent) do
            if m.seat == seat and m.kind == hostMod.COUNTDOWN_KIND then
                value = m.seconds
            end
        end
        return value
    end
    world.time = 0
    world.status = { phase = 2, hosting = 1, players = 3, slot = 0, ready0 = 1, ready1 = 1 }
    _IsaacLan.net_poll()
    world.time = 15000
    _IsaacLan.net_poll()
    expect(lastTo(1) == 5 and lastTo(2) == 5, "countdown: guests see 5 s left")
    world.status.players, world.time = 4, 15016
    _IsaacLan.net_poll()
    expect(
        lastTo(1) == 10 and lastTo(2) == 10 and lastTo(3) == 10,
        "join at 5 s: every guest and the new seat see 10 s"
    )
    local joinLogged = false
    for _, line in ipairs(world.log) do
        joinLogged = joinLogged or line:find("COUNTDOWN join players=4 seconds=10", 1, true) ~= nil
    end
    expect(joinLogged and hostMod.counters.countdown_join_floor == 1, "join floor logged")
end

-- Item 7 (roster view): the run ends about 1 s after the last guest is down; the poll wrap hands
-- upstream a connected mask without seat 0; rules and challenges that count seat 0 are switched off
-- in the lobby before a start.
do
    expect(M.END_FRAMES == 30, "run end: about 1 s (30 logic frames) after the last guest is down")
    local hostMod = load(true, function()
        _IsaacLan.net_room_options = function()
            return {
                { key = "friendlyFire", flag = 1 },
                { key = "lootRoll", flag = 4 },
                { key = "autoTeleport", flag = 8 },
            }
        end
        _IsaacLan.net_challenges = function()
            return { ["1003"] = { route = "battle_royale" }, ["7"] = { route = "mom" } }
        end
    end)
    -- Without the roster global (switch off on this end of the test): the mask is upstream's.
    _G._NetfixRoster = nil
    world.status = { phase = 3, hosting = 1, players = 3, slot = 0, connected = 7 }
    expect(_IsaacLan.net_poll().connected == 7, "no roster: connected untouched")
    -- With the roster (seat 0 hidden on a dedicated host): seat 0 is not one of everyone.
    _G._NetfixRoster = {
        members = function(seats)
            return seats & ~1
        end,
        blockedRuleFlags = function(definitions)
            local flags = 0
            for _, d in ipairs(definitions or {}) do
                if d.key == "lootRoll" or d.key == "autoTeleport" then
                    flags = flags | d.flag
                end
            end
            return flags
        end,
        offeredChallenge = function(definition)
            return not (definition and definition.route == "battle_royale")
        end,
    }
    world.status = { phase = 3, hosting = 1, players = 3, slot = 0, connected = 7 }
    expect(_IsaacLan.net_poll().connected == 6, "dedicated: connected without seat 0")
    world.status = { phase = 3, hosting = 0, players = 3, slot = 1, connected = 7 }
    expect(_IsaacLan.net_poll().connected == 7, "not hosting: untouched")
    -- Pure decision.
    local defs = _IsaacLan.net_room_options()
    local action, value = hostMod.offerAction({ roomOptions = 1 | 4 | 8 }, _NetfixRoster, defs)
    expect(action == "room_options" and value == "1", "offer: loot roll and auto-teleport off")
    action = hostMod.offerAction({ roomOptions = 1 }, _NetfixRoster, defs)
    expect(action == nil, "offer: friendly fire stays")
    action, value = hostMod.offerAction(
        { roomOptions = 0, challenge = 1003 },
        _NetfixRoster,
        defs,
        { route = "battle_royale" }
    )
    expect(action == "challenge" and value == "0", "offer: battle royale cleared")
    expect(hostMod.offerAction({ roomOptions = 4 }, nil, defs) == nil, "offer: no roster, no fix")
    -- Item 11: the server's mode (a challenge route) is selected before any start.
    local list = {
        ["1003"] = { id = 1003, route = "battle_royale", team_available = true },
        ["1900"] = { id = 1900, route = "example_mode", team_available = true },
    }
    action, value = hostMod.modeAction({ challenge = 0 }, "example_mode", list)
    expect(action == "challenge" and value == "1900", "mode: selects the route's challenge")
    expect(hostMod.modeAction({ challenge = 1900 }, "example_mode", list) == nil, "mode: selected")
    expect(hostMod.modeAction({ challenge = 0 }, nil, list) == nil, "mode: none asked")
    expect(hostMod.modeAction({ challenge = 0 }, "", list) == nil, "mode: empty name")
    action, value = hostMod.modeAction({ challenge = 0 }, "nothing", list)
    expect(action == "wait" and value == "unknown", "mode: unknown route waits")
    list["1900"].team_available = false
    action, value = hostMod.modeAction({ challenge = 0 }, "example_mode", list)
    expect(action == "wait" and value == "unavailable", "mode: a guest without the switch waits")
    expect(hostMod.inputSilent(5) == false, "inputSilent: a seat never silent")
    expect(hostMod.modeHoldsRunEnd() == false, "modeHoldsRunEnd: no mode module")
    -- In the lobby: the fix is sent before any start, then the start follows.
    world.commands = {}
    world.status = {
        phase = 2,
        hosting = 1,
        players = 2,
        slot = 0,
        ready0 = 1,
        ready1 = 1,
        roomOptions = 4,
        challenge = 0,
    }
    for _ = 1, hostMod.START_SETTLE + 5 do
        _IsaacLan.net_poll()
    end
    local first = world.commands[1]
    expect(first and first[1] == "room_options" and first[2] == "0", "lobby: rule fix first")
    local started = false
    for _, command in ipairs(world.commands) do
        started = started or command[1] == "start"
    end
    expect(not started, "lobby: no start while the rule is on")
    world.status.roomOptions = 0
    for _ = 1, hostMod.START_RETRY + 5 do
        _IsaacLan.net_poll()
    end
    started = false
    for _, command in ipairs(world.commands) do
        started = started or command[1] == "start"
    end
    expect(started, "lobby: starts once the rule is off")
    _G._NetfixRoster = nil
end

-- Item 3: a guest lying dead (MC_POST_PLAYER_UPDATE only, no MC_POST_PEFFECT_UPDATE) counts as down
-- from its death; seat 0's death sounds are not passed on for SEAT0_DEATH_MUTE_MS.
do
    local mod, cbs = load(true)
    world.status = { phase = 3, hosting = 1, players = 2, slot = 0, connected = 3 }
    _IsaacLan.net_poll()
    local s0, s1 = world.players[0], world.players[1]
    s0.killed, s1.dead, s1.ghost = 0, false, false
    local function deadStep()
        world.frame = world.frame + 1
        fire(cbs, "MC_POST_PLAYER_UPDATE", s1)
        fire(cbs, "MC_POST_PEFFECT_UPDATE", s0)
        fire(cbs, "MC_POST_PLAYER_UPDATE", s0)
    end
    deadStep()
    s1.dead = true -- dies: its PEFFECT update stops, its player update goes on
    for _ = 1, mod.END_FRAMES - 1 do
        deadStep()
    end
    expect(s0.killed == 0, "dead guest: not before END_FRAMES frames")
    deadStep()
    expect(s0.killed == 1, "dead guest: seat 0 killed END_FRAMES frames after the death")
    -- Seat 0's death sounds: dropped from the guests' events, other sounds kept.
    local function event(serial, id)
        return string.pack(">I4I4I4fI4Bff", serial, 1, id, 1.0, 0, 0, 1.0, 0.0)
    end
    world.sounds = event(1, 30) .. event(2, 217) .. event(3, 217) .. event(4, 165)
    local bytes, levels = _IsaacLan.sound_events(1, 0, 84, 0)
    expect(bytes == event(4, 165) and levels == "levels", "seat 0 death: its sounds dropped")
    expect(mod.counters.seat0_death_sounds_dropped == 1, "seat 0 death: counted")
    world.time = world.time + mod.SEAT0_DEATH_MUTE_MS + 1
    bytes = _IsaacLan.sound_events(1, 0, 84, 0)
    expect(bytes == world.sounds, "after the mute window: every sound passes")
    expect(mod.withoutDeathSounds("abc") == "abc", "unparsable bytes unchanged")
    world.sounds = nil
end

-- Items 3 and 8: seat 0 stays invisible while it dies, effects of its death near it are removed;
-- an enemy whose target is seat 0 goes for the nearest living guest in seat 0's room.
do
    local mod, cbs = load(true)
    world.status = { phase = 3, hosting = 1, players = 2, slot = 0, connected = 3 }
    _IsaacLan.net_poll()
    world.players[2] = nil
    local s0, s1 = world.players[0], world.players[1]
    world.frame = world.frame + 1
    fire(cbs, "MC_POST_PLAYER_UPDATE", s1)
    s0.Visible = true -- the native death animation shows it again
    fire(cbs, "MC_POST_PLAYER_UPDATE", s0)
    expect(
        s0.Visible == false and s0.EntityCollisionClass == 0,
        "seat 0: hidden in the player update too"
    )
    -- Item 8.
    local function npc(target)
        local n = { Position = { X = 330, Y = 380 }, Target = nil }
        function n:GetPlayerTarget()
            return target
        end
        return n
    end
    s1.Visible = true
    local enemy = npc(s0)
    fire(cbs, "MC_NPC_UPDATE", enemy)
    expect(enemy.Target == s1, "enemy on seat 0: retargeted to the guest")
    local other = npc(s1)
    fire(cbs, "MC_NPC_UPDATE", other)
    expect(other.Target == nil, "enemy on a guest: untouched")
    world.room = 85
    local away = npc(s0)
    fire(cbs, "MC_NPC_UPDATE", away)
    expect(away.Target == nil, "enemy in another room: untouched")
    world.room = 84
    s1.dead = true
    local lonely = npc(s0)
    fire(cbs, "MC_NPC_UPDATE", lonely)
    expect(lonely.Target == nil, "no living guest in the room: untouched")
    -- Item 3: kill seat 0, then an effect at its spot is removed, one far away is not.
    for _ = 1, mod.END_FRAMES + 1 do
        world.frame = world.frame + 1
        fire(cbs, "MC_POST_PLAYER_UPDATE", s1)
        fire(cbs, "MC_POST_PLAYER_UPDATE", s0)
    end
    expect(s0.killed == 1, "seat 0 killed")
    local function effect(x)
        local e = { Position = { X = x, Y = 380 }, Visible = true, removed = false }
        function e:Remove()
            self.removed = true
        end
        return e
    end
    local near, far = effect(325), effect(100)
    fire(cbs, "MC_POST_EFFECT_INIT", near)
    fire(cbs, "MC_POST_EFFECT_INIT", far)
    expect(near.removed and near.Visible == false, "seat 0 death effect removed")
    expect(not far.removed and far.Visible, "an effect elsewhere stays")
    world.time = world.time + mod.SEAT0_DEATH_MUTE_MS + 1
    _IsaacLan.sound_events(1, 0, 84, 0) -- the mute window ends
    local late = effect(325)
    fire(cbs, "MC_POST_EFFECT_INIT", late)
    expect(not late.removed, "after the window: effects stay")
end

-- Version 2: the "starting now" state of 0x80, the server's name (0x81), and what netfix/ui reads.
do
    local mod = load(true)
    local seconds, state = mod.decodeCountdown(mod.encodeCountdown(12))
    expect(seconds == 12 and state == 1, "0x80: counting")
    seconds, state = mod.decodeCountdown(mod.encodeCountdown(0, true))
    expect(seconds == 0 and state == 2, "0x80: starting now")
    seconds, state = mod.decodeCountdown(mod.encodeCountdown(0))
    expect(seconds == 0 and state == 0, "0x80: nothing")
    expect(mod.decodeCountdown(string.pack(">BB", 1, 0)) == 0, "0x80: counting with 0 s is nothing")
    -- lobbyAction's fourth value: everyone ready (settling, then the start), or the countdown ran out.
    local lobby = { polls = 0 }
    local everyone = { players = 2, ready0 = 1, ready1 = 1 }
    local _, _, _, starting = mod.lobbyAction(everyone, lobby, 2, 0)
    expect(starting == true, "everyone ready: starting while it settles")
    lobby.polls = mod.START_SETTLE
    local action
    action, _, _, starting = mod.lobbyAction(everyone, lobby, 2, 0)
    expect(action == "start" and starting == true, "the start itself: starting")
    local partial = { players = 3, ready0 = 1, ready1 = 1, ready2 = 0 }
    lobby = { polls = 0 }
    _, _, seconds, starting = mod.lobbyAction(partial, lobby, 2, 0)
    expect(seconds == 20 and starting == false, "counting: not starting")
    _, _, seconds, starting = mod.lobbyAction(partial, lobby, 2, mod.COUNTDOWN_MS)
    expect(seconds == 0 and starting == true, "countdown over: starting")
    -- Names: control characters out, trimmed, at most 48 bytes at a character boundary.
    expect(mod.serverName("  北京一号 \n") == "北京一号", "name trimmed")
    expect(mod.serverName("a\1b\tc") == "abc", "control characters removed")
    expect(mod.serverName("") == nil and mod.serverName("   ") == nil, "empty name")
    expect(mod.serverName("\255\254") == nil and mod.serverName(42) == nil, "not UTF-8")
    local long = mod.serverName(string.rep("以", 20)) -- 60 bytes
    expect(#long == 48 and utf8.len(long) == 16, "long name cut at a character: " .. #long)
end

-- The host sends the name once per lobby to every guest seat; a guest keeps it for netfix/ui.
do
    local sent = {}
    local hostMod = load(true, function()
        _IsaacLan.netfix.send = function(seat, kind, payload, reliable)
            sent[#sent + 1] = { seat = seat, kind = kind, payload = payload, reliable = reliable }
            return true
        end
        _G._IsaacLanStatus = function()
            return world.status
        end
    end)
    _G._NetfixServerName = " 北京一号 "
    world.time = 0
    world.status = { phase = 2, hosting = 1, players = 3, slot = 0, ready0 = 1 }
    _IsaacLan.net_poll()
    _IsaacLan.net_poll()
    local names = {}
    for _, m in ipairs(sent) do
        if m.kind == hostMod.NAME_KIND then
            names[#names + 1] = m
        end
    end
    expect(
        #names == 2
            and names[1].seat == 1
            and names[2].seat == 2
            and names[1].payload == "北京一号"
            and names[1].reliable,
        "name: once to each guest seat, reliable"
    )
    local state = hostMod.lobbyState()
    expect(state and state.name == "北京一号" and state.state == 0, "host: lobby state")
    -- Everyone ready: the guests are told "starting now".
    world.status = { phase = 2, hosting = 1, players = 2, slot = 0, ready0 = 1, ready1 = 1 }
    _IsaacLan.net_poll()
    local last
    for _, m in ipairs(sent) do
        if m.kind == hostMod.COUNTDOWN_KIND and m.seat == 1 then
            last = m.payload
        end
    end
    local seconds, s = hostMod.decodeCountdown(last)
    expect(seconds == 0 and s == 2, "everyone ready: guests see starting now")
    expect(hostMod.lobbyState().state == 2, "host: starting now")
    _G._NetfixServerName = nil

    -- A stock guest: the name and the state arrive on the channel.
    local handlers, inbox = {}, {}
    local guest = load({ channel = true }, function()
        _IsaacLan.netfix.on = function(kind, fn)
            handlers[kind] = fn
        end
        _IsaacLan.netfix.dispatch = function()
            while #inbox > 0 do
                local m = table.remove(inbox, 1)
                handlers[m[2]](m[1], m[3], true, m[2])
            end
        end
        _G._IsaacLanStatus = function()
            return world.status
        end
    end)
    world.status = { phase = 2, hosting = 0, players = 3, slot = 1 }
    world.announced.dedicated_host = true
    inbox[#inbox + 1] = { 0, guest.NAME_KIND, "北京一号" }
    inbox[#inbox + 1] = { 0, guest.COUNTDOWN_KIND, guest.encodeCountdown(14) }
    local view = guest.lobbyState()
    expect(
        view and view.name == "北京一号" and view.state == 1 and view.seconds == 14,
        "guest view"
    )
    inbox[#inbox + 1] = { 0, guest.COUNTDOWN_KIND, guest.encodeCountdown(0, true) }
    view = guest.lobbyState()
    expect(view.state == 2 and view.seconds == 0, "guest: starting now")
    world.announced.dedicated_host = false
    expect(guest.lobbyState() == nil, "an ordinary host: no lobby state")
    world.announced.dedicated_host = true
    world.status = { phase = 0, hosting = 0, players = 0 }
    expect(guest.lobbyState() == nil, "out of the lobby: nothing")
    world.status = { phase = 2, hosting = 0, players = 3, slot = 1 }
    view = guest.lobbyState()
    expect(view.name == nil, "a new session starts without a name")
    expect(guest.guestExitRemaining() == nil, "no game over: nothing")
end
-- The death screen: ms left before the guest goes back to the lobby (the strip netfix/ui draws).
do
    local guest, callbacks = load({ channel = true }, function()
        _G._IsaacLanStatus = function()
            return world.status
        end
    end)
    world.announced.dedicated_host = true
    world.status = { phase = 3, hosting = 0, players = 2, slot = 1 }
    world.time = 50000
    fire(callbacks, "MC_POST_GAME_END", true)
    expect(guest.guestExitRemaining() == guest.GUEST_EXIT_DELAY_MS, "death screen: 5 s to go")
    world.time = 52000
    expect(guest.guestExitRemaining() == guest.GUEST_EXIT_DELAY_MS - 2000, "death screen: 3 s")
end

local function loggedCount(text)
    local n = 0
    for _, line in ipairs(world.log) do
        if line:find(text, 1, true) then
            n = n + 1
        end
    end
    return n
end

-- Item 3 with two guests: a guest whose player stops updating (chat input, a teleport, a Boss intro,
-- a floor being loaded) keeps its newest state; only a guest known to be down or gone from the
-- connected mask lets the run end.
do
    local function setup()
        local mod, cbs = load(true)
        world.players[2] = player(2)
        world.status = { phase = 3, hosting = 1, players = 3, slot = 0, connected = 7 }
        _IsaacLan.net_poll()
        local s0 = world.players[0]
        -- One logic frame: the listed guests' players update (a dead one only in
        -- MC_POST_PLAYER_UPDATE), then seat 0's.
        local function frame(...)
            world.frame = world.frame + 1
            for _, p in ipairs({ ... }) do
                fire(cbs, "MC_POST_PLAYER_UPDATE", p)
                if not p.dead then
                    fire(cbs, "MC_POST_PEFFECT_UPDATE", p)
                end
            end
            fire(cbs, "MC_POST_PEFFECT_UPDATE", s0)
            fire(cbs, "MC_POST_PLAYER_UPDATE", s0)
        end
        return mod, s0, world.players[1], world.players[2], frame
    end

    -- One down, the other connected but without updates for 20 s: the run goes on.
    local mod, s0, s1, s2, frame = setup()
    frame(s1, s2)
    s1.dead = true
    for _ = 1, 600 do
        frame(s1)
    end
    expect(s0.killed == 0, "one down, the other silent for 600 frames: the run goes on")
    -- The silent one comes back alive: still no end.
    for _ = 1, 40 do
        frame(s1, s2)
    end
    expect(s0.killed == 0, "the other one updates again, alive: the run goes on")
    -- Its connection is removed (net/session.cpp remove): the dead guest is everyone, and down.
    world.status.connected = 1 | 2
    _IsaacLan.net_poll()
    for _ = 1, mod.END_FRAMES - 1 do
        frame(s1)
    end
    expect(s0.killed == 0, "other disconnected: not before END_FRAMES")
    frame(s1)
    expect(
        s0.killed == 1 and loggedCount("RUN_END guests=1 connected=3") == 1,
        "one down, the other disconnected: the run ends"
    )

    -- A guest that went silent alive and is still connected never counts as down, even when the
    -- other is a co-op ghost for a long time.
    mod, s0, s1, s2, frame = setup()
    frame(s1, s2)
    s1.ghost = true
    for _ = 1, 3000 do
        frame(s1)
    end
    expect(s0.killed == 0, "a ghost and a silent living guest: no end after 100 s")

    -- Both down: the run ends END_FRAMES (about 1 s) after the second death.
    mod, s0, s1, s2, frame = setup()
    frame(s1, s2)
    s1.dead = true
    for _ = 1, 100 do
        frame(s1, s2)
    end
    s2.dead = true
    for _ = 1, mod.END_FRAMES - 1 do
        frame(s1, s2)
    end
    expect(s0.killed == 0, "both down: not before END_FRAMES")
    frame(s1, s2)
    expect(
        s0.killed == 1 and loggedCount("RUN_END guests=2 connected=7") == 1,
        "both down: the run ends after END_FRAMES"
    )

    -- Extra lives: a dead guest with an extra life is not down (as before); once it has none, it is.
    mod, s0, s1, s2, frame = setup()
    frame(s1, s2)
    s1.dead, s1.lives = true, 1
    s2.ghost = true
    for _ = 1, mod.END_FRAMES + 10 do
        frame(s1, s2)
    end
    expect(s0.killed == 0, "a dead guest with an extra life is not down")
    s1.lives = 0
    for _ = 1, mod.END_FRAMES do
        frame(s1, s2)
    end
    expect(s0.killed == 1, "no extra life left: down, the run ends")

    -- A connected guest never seen (it has not updated since the run started) counts as alive.
    mod, s0, s1, s2, frame = setup()
    frame(s1)
    s1.dead = true
    for _ = 1, 200 do
        frame(s1)
    end
    expect(s0.killed == 0, "a connected guest never seen: alive, no end")
end

-- Item 9: the name is resent in the lobby, sent to a seat that rejoins during a run, and a guest
-- keeps it through the run and the way back to the lobby.
do
    local sent = {}
    local hostMod = load(true, function()
        _IsaacLan.netfix.send = function(seat, kind, payload)
            sent[#sent + 1] = { seat = seat, kind = kind, payload = payload }
            return true
        end
    end)
    local function names(seat)
        local n = 0
        for _, m in ipairs(sent) do
            if m.kind == hostMod.NAME_KIND and m.seat == seat then
                n = n + 1
            end
        end
        return n
    end
    _G._NetfixServerName = "Basement 1"
    world.time = 0
    world.status = { phase = 2, hosting = 1, players = 3, slot = 0, ready0 = 1, connected = 7 }
    _IsaacLan.net_poll()
    _IsaacLan.net_poll()
    expect(names(1) == 1 and names(2) == 1, "lobby: the name once to each guest seat")
    world.time = hostMod.NAME_RESEND_MS - 1
    _IsaacLan.net_poll()
    expect(names(1) == 1, "lobby: not again before NAME_RESEND_MS")
    world.time = hostMod.NAME_RESEND_MS
    _IsaacLan.net_poll()
    expect(names(1) == 2 and names(2) == 2, "lobby: again after NAME_RESEND_MS")
    -- The run: everyone already has it; a seat whose connection is removed and comes back gets it.
    world.status = { phase = 3, hosting = 1, players = 3, slot = 0, connected = 7 }
    _IsaacLan.net_poll()
    expect(names(1) == 2 and names(2) == 2, "run start: not sent again")
    world.status.connected = 1 | 2
    _IsaacLan.net_poll()
    world.status.connected = 7
    _IsaacLan.net_poll()
    _IsaacLan.net_poll()
    expect(names(2) == 3 and names(1) == 2, "run: a rejoined seat is sent the name once")
    expect(loggedCount("NAME sent seat=2 rejoined") == 1, "rejoin logged")
    _G._NetfixServerName = nil

    -- A guest: the name arrives while it still says "returning" (10) and stays for the lobby.
    local handlers, inbox = {}, {}
    local guest = load({ channel = true }, function()
        _IsaacLan.netfix.on = function(kind, fn)
            handlers[kind] = fn
        end
        _IsaacLan.netfix.dispatch = function()
            while #inbox > 0 do
                local m = table.remove(inbox, 1)
                handlers[m[2]](m[1], m[3], true, m[2])
            end
        end
        _IsaacLan.net_phases = function()
            return {
                idle = 0,
                connecting = 1,
                lobby = 2,
                running = 3,
                failed = 4,
                closed = 5,
                finishing = 6,
                loading = 7,
                leaving = 8,
                waiting = 9,
                returning = 10,
            }
        end
        _G._IsaacLanStatus = function()
            return world.status
        end
    end)
    world.announced.dedicated_host = true
    world.status = { phase = 2, hosting = 0, players = 3, slot = 1 }
    inbox[#inbox + 1] = { 0, guest.NAME_KIND, "Basement 1" }
    expect(guest.lobbyState().name == "Basement 1", "guest: named in the first lobby")
    for _, phase in ipairs({ 7, 3, 6, 10 }) do
        world.status.phase = phase
        expect(guest.lobbyState() == nil, "guest: no lobby state in phase " .. phase)
    end
    world.status.phase = 2
    expect(guest.lobbyState().name == "Basement 1", "guest: the name kept back in the lobby")
    world.status.phase = 10
    inbox[#inbox + 1] = { 0, guest.NAME_KIND, "Basement 2" }
    guest.lobbyState()
    world.status.phase = 2
    expect(
        guest.lobbyState().name == "Basement 2",
        "guest: a name that arrives while still returning is kept"
    )
    for _, phase in ipairs({ 1, 4, 5, 0 }) do
        world.status.phase = 2
        inbox[#inbox + 1] = { 0, guest.NAME_KIND, "Basement 1" }
        guest.lobbyState()
        world.status.phase = phase
        guest.lobbyState()
        world.status.phase = 2
        expect(
            guest.lobbyState().name == nil,
            "guest: forgotten outside a session, phase " .. phase
        )
    end
    expect(guest.keepsName(3, _IsaacLan.net_phases()) and not guest.keepsName(nil, {}), "keepsName")
end

-- Item 10: the native game shows players again when it places them; a player of a hidden seat is
-- made invisible on a new room / floor / run / player and after every render, on both ends, only
-- when the roster view hides seats.
do
    local function roster(hidden)
        return {
            hidden = function()
                return hidden
            end,
            shown = function(seat, mask)
                return (mask >> seat) & 1 == 0
            end,
        }
    end
    local function owners(list)
        _IsaacLan.player_owner = function(p)
            return list[p.seat] or -2
        end
    end
    -- The host: seat 0 is shown again by a new floor, hidden at once; a guest is left alone.
    local hostMod, cbs = load(true)
    world.status = { phase = 3, hosting = 1, players = 2, slot = 0, connected = 3 }
    _IsaacLan.net_poll()
    owners({ [0] = 1, [1] = 2 })
    _G._NetfixRoster = roster(1)
    local s0, s1 = world.players[0], world.players[1]
    for _, id in ipairs({
        "MC_POST_NEW_ROOM",
        "MC_POST_NEW_LEVEL",
        "MC_POST_GAME_STARTED",
        "MC_POST_PLAYER_INIT",
        "MC_POST_RENDER",
    }) do
        s0.Visible, s0.EntityCollisionClass, s1.Visible = true, 4, true
        fire(cbs, id, s0)
        expect(
            s0.Visible == false and s0.EntityCollisionClass == 0 and s1.Visible == true,
            "host: seat 0 hidden after " .. id
        )
    end
    expect(hostMod.counters.spectator_hidden == 5, "host: counted")
    -- The roster hides nothing (an ordinary session): nothing changes.
    _G._NetfixRoster = roster(0)
    s0.Visible = true
    fire(cbs, "MC_POST_NEW_ROOM")
    expect(s0.Visible == true, "nothing hidden: seat 0 untouched")

    -- A guest of a dedicated host: its copy of seat 0 is hidden; its collision is not touched (the
    -- host's view carries it). At a run start its first player has no owner yet: the heads map says
    -- it is seat 0's.
    local _, guestCbs = load({ channel = true })
    world.status = { phase = 3, hosting = 0, players = 2, slot = 1, connected = 3 }
    _G._NetfixRoster = roster(1)
    owners({ [1] = 2 }) -- seat 0's copy has no owner yet
    s0, s1 = world.players[0], world.players[1]
    s0.Visible, s0.EntityCollisionClass, s1.Visible = true, 4, true
    fire(guestCbs, "MC_POST_GAME_STARTED")
    expect(
        s0.Visible == false and s0.EntityCollisionClass == 4 and s1.Visible == true,
        "guest: seat 0's copy hidden from the heads map, its own player left alone"
    )
    -- A guest whose seat has no owner and no head is left alone.
    world.players[2] = player(2)
    world.players[2].Visible = true
    _IsaacLan.rooms_heads = function()
        return { ["0"] = 0, ["1"] = 1 }
    end
    fire(guestCbs, "MC_POST_RENDER")
    expect(world.players[2].Visible == true, "guest: a player with no seat yet is left alone")
    _G._NetfixRoster = nil
    s0.Visible = true
    fire(guestCbs, "MC_POST_RENDER")
    expect(s0.Visible == true, "no roster: nothing changes")
end

if failures > 0 then
    io.stderr:write(failures .. " failure(s)\n")
    os.exit(1)
end
print("dedicated_host_test: ok")
