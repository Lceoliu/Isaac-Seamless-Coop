-- netfix switch `dedicated_host` (outer docs/DESIGN_SERVER.md section 11): the host process is an
-- unattended server. The C++ half (core/netfix/dedicated_host.h, seams S50-S55) places a returning
-- guest where it left and lets the session go back to the lobby after a game over.
--
-- Two roles, decided at load:
--   host role:  the local switch dedicated_host (a server only). Everything listed below.
--   guest role: the local switch channel only (no dedicated_host needed, a stock guest). Besides
--               the 0x80 / 0x81 handlers and item 10 (which acts only when the roster view hides
--               seats), it registers MC_POST_GAME_END, which asks native.netfix.announced
--               whether the host of this session announced dedicated_host; only then does the guest
--               leave its death screen after GUEST_EXIT_DELAY_MS (its native death screen waits for a
--               key the session's virtual input never delivers, so it would otherwise stay there and
--               keep the host in "returning"). A victory ending plays out.
-- Neither role (no channel, no switch): nothing is registered and the table has no functions.
-- The host role wraps three upstream natives at load (native.net_poll, native.net_gate,
-- native.sound_events; listed in
-- netfix/README.md, "runtime wraps", and checked by tests/netfix/test_netfix_wraps.py); when either is
-- missing it logs DISABLED and installs nothing.
--
-- What the host role does:
--   1. Seat 0 is a spectator: its player is invisible (Visible = false, which the host's view
--      carries to every guest), has no entity collision, takes no damage and its input is always
--      neutral (the sampled bytes are replaced by zero bytes of the same length). The native game
--      shows every player again whenever it places them (a new room or floor, a new run: lab run
--      20261206-094837-ui-phase1d-probe-old, MC_POST_NEW_ROOM sees Visible = true on both ends), so
--      both roles hide the roster's hidden seats then too, and after every render (item 10).
--   2. A guest whose input stops arriving for SILENT_MS takes no damage until input arrives again or
--      upstream's connection timeout parks it (net/session.cpp: empty input after 500 ms, removal
--      after 15 s). A short hiccup therefore never costs health; the character stands still meanwhile
--      (upstream's empty input), as before.
--   3. Run end: "everyone" is the guests in the session's connected mask (the roster view's
--      everyone: seat 0 is never one). When every one of them is down, i.e. its player's newest state
--      is a co-op ghost, or dead without extra lives, for END_FRAMES logic frames, seat 0 is killed,
--      so the native rule "the last living player died" ends the run as in any session (game over).
--      A connected guest whose player has not updated for a while (chat input, a teleport, a Boss
--      intro, a floor being loaded, a paused window) keeps its newest state, and one never seen yet
--      counts as alive: only a guest known to be down, or no longer connected, lets the run end. The
--      seats are observed in MC_POST_PLAYER_UPDATE too, which also runs while a player lies dead
--      (MC_POST_PEFFECT_UPDATE does not), so the count starts at the death itself, not at the co-op
--      ghost. Seat 0's own
--      death stays unseen and unheard by guests in its room (lab run
--      20261206-060609-ui-phase1-dedicated-one: before this, its body, its co-op ghost, a blood
--      splat and three death sounds showed up next to a dead guest): seat 0 stays invisible in
--      MC_POST_PLAYER_UPDATE too (its death animation turns it visible otherwise), effects spawned
--      at its kill near its position are removed, and native.sound_events drops player-death
--      sounds for SEAT0_DEATH_MUTE_MS after the kill.
--   8. Enemies: native AI targets seat 0 when it shares a room with them (lab: a Gaper spawned next
--      to a guest sat on seat 0's invisible spot; EntityFlag.FLAG_NO_TARGET on seat 0 changed
--      nothing). An enemy whose player target is seat 0 gets npc.Target = the nearest living guest
--      in its room (lab: the Gaper then went for the guest). With no guest in the room nothing
--      changes (nobody sees it).
--   4. After a game end (MC_POST_GAME_END, either kind) the host leaves its own ending after
--      EXIT_DELAY_MS through native.net_engine_exit(0) (no save); the session then goes back to the
--      lobby (seam S54) once the guests are back.
--   5. In the lobby: seat 0 picks character 0 and marks itself ready; once at least one guest is in
--      (or _NetfixDedicatedMinPlayers seats) and every seat is ready, it starts a run with a random
--      seed and the guests' own choices. While some guests are ready and others are not, a
--      COUNTDOWN_MS countdown runs and then starts the run with everyone (kind 0x80 shows it on
--      the guests' lobby screens). A seat that joins while it runs leaves at least JOIN_FLOOR_MS
--      on it (never more than COUNTDOWN_MS, never less than what was left).
--   6. Empty run: a run with no guest connected (the session's connected mask holds seat 0 only)
--      for EMPTY_RUN_GRACE_MS ends like item 3 (seat 0 is killed, game over, item 4 leads back to
--      the lobby), so new players can join again. A guest that comes back within the grace keeps
--      its run and character. _NetfixDedicatedEmptyRunGraceMs (e.g. from the server's start
--      script) replaces the grace.
--   9. Server name (version 2): the start script may name the server (global _NetfixServerName,
--      deploy/server/server-scenario.lua from NETFIX_SERVER_NAME); the host sends it to every guest
--      seat (kind 0x81, reliable) on each lobby entry and again every NAME_RESEND_MS in the lobby, and
--      to a guest that joins the connected mask during a run (a reconnect). A guest keeps it for the
--      whole session (it forgets it only outside one: idle, connecting, failed, closed). The
--      countdown message (0x80) also says "everyone is ready, starting now" (state 2) while the start
--      settles. Guests show both through netfix/ui.
--  10. Both roles (when the roster view hides seats, i.e. in a dedicated session only): after
--      MC_POST_NEW_ROOM, MC_POST_NEW_LEVEL, MC_POST_GAME_STARTED, MC_POST_PLAYER_INIT and every
--      MC_POST_RENDER, a player of a hidden seat is made invisible. A guest needs it most: after a
--      floor change its native level start shows its own copy of seat 0 (lying down, then standing)
--      until its first view of the new floor, about 3 s on the lab machine; at a run start its first
--      native player, which becomes seat 0's copy, is drawn for about 1.3 s before any view. A
--      player's seat comes from native.player_owner, else from native.rooms_heads.
--   7. Roster view (netfix/lua/roster.lua, outer docs/DESIGN_UI.md section 3): seat 0 is not one of
--      "everyone". The poll wrap hands upstream a status whose connected mask leaves seat 0 out, so
--      the restart vote and the animation-skip vote count the guests only (two guests: 1/2). In the
--      lobby, rules and challenges that would count seat 0 as a player (loot roll, auto-teleport,
--      battle royale) are switched off before a start (DESIGN_UI 3.3).
--  11. Server mode: the start script may name a mode (global _NetfixServerMode,
--      deploy/server/server-scenario.lua from NETFIX_SERVER_MODE). The value is a challenge route,
--      in the lobby the host selects the challenge with that route (once the
--      guests' access allows it, i.e. every guest has the mode's switch) and starts nothing while
--      it is not selected. While that mode's run is in progress, item 3's "every guest down" end
--      is left to the mode (holdsRunEnd); item 6 (empty run) still applies.
--      M.inputSilent(seat) tells the mode which guests item 2 protects.
-- Opening the lobby (the "host" command with a port) is left to whoever starts the server.
local native = _IsaacLan
local netfix = native and native.netfix
local M = { counters = {} }
if not (netfix and netfix.enabled) then
    return M
end
local HOST_ROLE = netfix.enabled("dedicated_host")
local GUEST_ROLE = netfix.enabled("channel") and type(netfix.announced) == "function"
if not (HOST_ROLE or GUEST_ROLE) then
    return M
end
-- The host role wraps these upstream natives; a renamed or missing one disables the role.
local WRAPPED = { "net_poll", "net_gate", "sound_events" }
if HOST_ROLE then
    for _, name in ipairs(WRAPPED) do
        if type(native[name]) ~= "function" then
            Isaac.DebugString("LAN_NETWORK NETFIX_DEDICATED DISABLED missing=" .. name)
            HOST_ROLE = false
            break
        end
    end
end
if not (HOST_ROLE or GUEST_ROLE) then
    return M
end
M.HOST_ROLE, M.GUEST_ROLE = HOST_ROLE, GUEST_ROLE

local SILENT_MS = 750 -- input age that makes a guest's character damage-proof
local END_FRAMES = 30 -- 1 s of logic frames with every connected guest down before the run ends
local EXIT_DELAY_MS = 3000 -- the host's own ending runs this long before it leaves it
local EXIT_RETRY_MS = 1000
local GUEST_EXIT_DELAY_MS = 5000 -- a guest of a dedicated host sees its death screen this long
local EXIT_GIVE_UP_MS = 60000
local CHOOSE_EVERY = 60 -- polls between two "choose" commands while seat 0 is not ready
local START_RETRY = 300 -- polls before the same lobby tries "start" again
local START_SETTLE = 120 -- polls (about 2 s) everyone must have been ready before a start
local COUNTDOWN_MS = 20000 -- lobby auto-start once at least one guest is ready
local JOIN_FLOOR_MS = 10000 -- a join during the countdown leaves at least this much on it
local COUNTDOWN_KIND = 0x80 -- net/netfix/kinds.h dedicated_lobby_countdown, reliable lane
-- state (0 none, 1 counting down, 2 everyone ready and starting now), whole seconds left (0 unless 1)
local COUNTDOWN_FORMAT = ">BB"
local NAME_KIND = 0x81 -- net/netfix/kinds.h dedicated_server_name, reliable lane: the name's bytes
local NAME_BYTES = 48 -- at most this many bytes of UTF-8, no control characters
local NAME_RESEND_MS = 5000 -- in the lobby, each guest seat is sent the name again this often
local EMPTY_RUN_GRACE_MS = 120000 -- a run with no guest connected this long goes back to the lobby
local SEAT0_DEATH_MUTE_MS = 3000 -- after seat 0 is killed its death sounds stay with the host
-- Sounds of a player's death (resources/scripts/enums.lua SoundEffect): heard by every guest in
-- seat 0's room when seat 0 dies (lab run 20261206-055519-ui-phase1-dedicated: ids 30, 217, 217 at seat 0's death).
local DEATH_SOUNDS = { [30] = true, [217] = true } -- SOUND_DEATH_BURST_SMALL, SOUND_ISAACDIES
local SOUND_EVENT_FORMAT = ">I4I4I4fI4Bff" -- presentation/audio.lua soundEvents
M.SILENT_MS, M.END_FRAMES = SILENT_MS, END_FRAMES
M.START_SETTLE, M.COUNTDOWN_MS, M.COUNTDOWN_KIND = START_SETTLE, COUNTDOWN_MS, COUNTDOWN_KIND
M.NAME_KIND, M.NAME_BYTES, M.GUEST_EXIT_DELAY_MS = NAME_KIND, NAME_BYTES, GUEST_EXIT_DELAY_MS
M.NAME_RESEND_MS = NAME_RESEND_MS
M.JOIN_FLOOR_MS, M.EMPTY_RUN_GRACE_MS, M.START_RETRY =
    JOIN_FLOOR_MS, EMPTY_RUN_GRACE_MS, START_RETRY
M.CHOOSE_EVERY = CHOOSE_EVERY
M.SEAT0_DEATH_MUTE_MS, M.DEATH_SOUNDS = SEAT0_DEATH_MUTE_MS, DEATH_SOUNDS

local owner = { Name = "Seamless Coop / dedicated_host" }
local function log(text)
    Isaac.DebugString("LAN_NETWORK NETFIX_DEDICATED " .. text)
end
local function count(name)
    M.counters[name] = (M.counters[name] or 0) + 1
end
local errors = 0
local function guarded(where, fn, ...)
    local ok, result = pcall(fn, ...)
    if not ok then
        errors = errors + 1
        if errors <= 5 then
            log("ERROR " .. where .. " " .. tostring(result))
        end
        return nil
    end
    return result
end
local function now()
    return Isaac.GetTime()
end

-- Pure decisions (tests/netfix/dedicated_host_test.lua) ------------------------------------------

-- A guest is silent when its newest input sequence has not changed for SILENT_MS.
function M.silent(changedAt, at)
    return changedAt ~= nil and at - changedAt > SILENT_MS
end

-- seats: { [seat] = { frame = last update, ghost = bool, dead = bool, lives = extra lives } }, each
-- seat's newest observed state, however old; connected: the session's connected mask (bit n = seat n).
-- Returns the number of connected guests (seats > 0 in the mask) and how many of them are known to be
-- down. A connected guest without an observed state counts as alive.
function M.guestsDown(seats, connected)
    local guests, down = 0, 0
    connected = math.type(connected) == "integer" and connected or 0
    local seat = 1
    while (connected >> seat) ~= 0 do
        if (connected >> seat) & 1 == 1 then
            guests = guests + 1
            local state = seats[seat]
            if state and (state.ghost or (state.dead and (state.lives or 0) == 0)) then
                down = down + 1
            end
        end
        seat = seat + 1
    end
    return guests, down
end

-- The start settings upstream's lobby menu sends (presentation/menu_model.lua): seed, difficulty,
-- then each seat's chosen character.
function M.startSettings(status)
    local settings = "RANDOM:0"
    for seat = 0, (status.players or 0) - 1 do
        settings = settings .. ":" .. tostring(status["choice" .. seat] or 0)
    end
    return settings
end

-- What the host does in the lobby on this poll: "choose", "start" or nil, plus value and the
-- remaining auto-start countdown in whole seconds (0 when inactive).
-- minPlayers: seats (seat 0 included) needed before a start, at least 2; the global
-- _NetfixDedicatedMinPlayers sets it (e.g. from the server's start script), default 2.
-- lobby: { polls = polls since the lobby opened, chose = poll of the last choose, started = poll of
-- the last start, readySince = poll everyone became ready, countdownSince = ms first guest readied,
-- players = seats at the previous poll }
-- A seat that joins (more seats than at the previous poll) while the countdown runs moves its
-- start so that at least JOIN_FLOOR_MS are left; more time left stays as it is.
function M.lobbyAction(status, lobby, minPlayers, atMs)
    local joined = lobby.players ~= nil and (status.players or 0) > lobby.players
    lobby.players = status.players or 0
    if status.ready0 ~= 1 then
        if not lobby.chose or lobby.polls - lobby.chose >= CHOOSE_EVERY then
            return "choose", "0:1", 0
        end
        return nil, nil, 0
    end
    local players = status.players or 0
    if players < math.max(2, minPlayers or 2) then
        lobby.readySince, lobby.countdownSince = nil, nil
        return nil, nil, 0
    end
    local guests = players - 1
    local readyGuests = 0
    for seat = 1, guests do
        if status["ready" .. seat] == 1 then
            readyGuests = readyGuests + 1
        end
    end
    if readyGuests == 0 then
        lobby.readySince, lobby.countdownSince = nil, nil
        return nil, nil, 0
    end
    -- The fourth value: everyone is ready (or the countdown ran out) and the run is about to start.
    if readyGuests == guests then
        lobby.countdownSince = nil
        -- Everyone ready for START_SETTLE polls first: settles simultaneous clicks cleanly.
        lobby.readySince = lobby.readySince or lobby.polls
        if lobby.polls - lobby.readySince < START_SETTLE then
            return nil, nil, 0, true
        end
        if not lobby.started or lobby.polls - lobby.started >= START_RETRY then
            return "start", M.startSettings(status), 0, true
        end
        return nil, nil, 0, true
    end
    -- Some guests ready, others unready: count down COUNTDOWN_MS, then bring everyone in with
    -- their chosen / previous character (or default 0 on the first lobby).
    lobby.readySince = nil
    atMs = atMs or 0
    local running = lobby.countdownSince ~= nil
    lobby.countdownSince = lobby.countdownSince or atMs
    local remaining = COUNTDOWN_MS - (atMs - lobby.countdownSince)
    if joined and running and remaining < JOIN_FLOOR_MS then
        lobby.countdownSince = atMs - (COUNTDOWN_MS - JOIN_FLOOR_MS)
        remaining = JOIN_FLOOR_MS
        lobby.joinFloors = (lobby.joinFloors or 0) + 1
    end
    if remaining <= 0 then
        if not lobby.started or lobby.polls - lobby.started >= START_RETRY then
            return "start", M.startSettings(status), 0, true
        end
        return nil, nil, 0, true
    end
    return nil, nil, math.max(1, math.ceil(remaining / 1000)), false
end

-- Empty run (item 6). state: nil, or { since = ms the last guest left, expired = true once
-- ended }; connected: the session's connected mask (bit 0 = seat 0); graceMs: the grace.
-- Returns the new state and the event of this poll: "start" (no guest any more), "cancel" (a
-- guest is back within the grace), "expire" (the grace is over: end the run, once) or nil.
function M.emptyRun(state, connected, atMs, graceMs)
    if ((connected or 0) & ~1) ~= 0 then
        if state and not state.expired then
            return nil, "cancel"
        end
        return state and state.expired and state or nil, nil
    end
    if not state then
        return { since = atMs }, "start"
    end
    if not state.expired and atMs - state.since >= graceMs then
        state.expired = true
        return state, "expire"
    end
    return state, nil
end

-- The grace in ms: the global _NetfixDedicatedEmptyRunGraceMs when it is a positive number.
function M.emptyRunGrace(value)
    value = tonumber(value)
    return (value and value > 0) and value or EMPTY_RUN_GRACE_MS
end

-- Item 7, the lobby: the command that switches off a rule or challenge the roster view does not
-- offer in a dedicated session ("room_options" with those flags cleared, or "challenge" 0), or nil.
-- definitions: native.net_room_options(); challenge: native.net_challenges()[status.challenge].
function M.offerAction(status, roster, definitions, challenge)
    if not roster then
        return nil
    end
    local options = status.roomOptions or 0
    local blocked = roster.blockedRuleFlags(definitions, 1) & options
    if blocked ~= 0 then
        return "room_options", tostring(options & ~blocked)
    end
    if (status.challenge or 0) ~= 0 and not roster.offeredChallenge(challenge, 1) then
        return "challenge", "0"
    end
    return nil
end

-- Item 11: the lobby command that selects the server's mode, or "wait" while it cannot be selected
-- yet, or nil (no mode, or it is selected). mode: a registered challenge route; challenges:
-- native.net_challenges() (keyed by id as text: { id, route, team_available }).
function M.modeAction(status, mode, challenges)
    if type(mode) ~= "string" or mode == "" then
        return nil
    end
    local wanted
    for _, definition in pairs(type(challenges) == "table" and challenges or {}) do
        if type(definition) == "table" and definition.route == mode then
            wanted = definition
        end
    end
    if not wanted then
        return "wait", "unknown"
    end
    if (status.challenge or 0) == wanted.id then
        return nil
    end
    if wanted.team_available == false then
        return "wait", "unavailable"
    end
    return "challenge", tostring(wanted.id)
end

-- Item 3: the sound events of one view without player-death sounds (presentation/audio.lua
-- soundEvents layout). Bytes that do not parse are returned unchanged.
function M.withoutDeathSounds(bytes)
    if type(bytes) ~= "string" or bytes == "" then
        return bytes, 0
    end
    local size = string.packsize(SOUND_EVENT_FORMAT)
    if #bytes % size ~= 0 then
        return bytes, 0
    end
    local kept, dropped = {}, 0
    for cursor = 1, #bytes, size do
        local event = bytes:sub(cursor, cursor + size - 1)
        local _, _, id = string.unpack(">I4I4I4", event)
        if DEATH_SOUNDS[id] then
            dropped = dropped + 1
        else
            kept[#kept + 1] = event
        end
    end
    return table.concat(kept), dropped
end

-- seconds > 0: counting down; starting: everyone ready, the run starts now (state 2).
function M.encodeCountdown(seconds, starting)
    seconds = (seconds and seconds > 0) and math.min(255, math.floor(seconds)) or 0
    local state = seconds > 0 and 1 or (starting and 2 or 0)
    return string.pack(COUNTDOWN_FORMAT, state, state == 1 and seconds or 0)
end

-- Returns the seconds left (0 unless counting down) and the state (0, 1 or 2); nil for bad bytes.
function M.decodeCountdown(bytes)
    if type(bytes) ~= "string" or #bytes ~= string.packsize(COUNTDOWN_FORMAT) then
        return nil
    end
    local state, seconds = string.unpack(COUNTDOWN_FORMAT, bytes)
    if state == 1 and seconds > 0 then
        return seconds, 1
    end
    return 0, state == 2 and 2 or 0
end

-- A server name as shown to players: control characters removed, spaces trimmed, at most NAME_BYTES
-- bytes cut at a character boundary; nil when nothing is left or the bytes are not UTF-8.
function M.serverName(value)
    if type(value) ~= "string" or not utf8.len(value) then
        return nil
    end
    local clean = value:gsub("%c", ""):match("^%s*(.-)%s*$")
    if #clean > NAME_BYTES then
        local cut = 0
        for position, code in utf8.codes(clean) do
            local last = position + #utf8.char(code) - 1
            if last > NAME_BYTES then
                break
            end
            cut = last
        end
        clean = clean:sub(1, cut):match("^(.-)%s*$")
    end
    return clean ~= "" and clean or nil
end

-- Item 9, a guest: whether a session phase still belongs to the session whose name it was sent
-- (lobby, running, and the steps between them: loading, finishing, waiting, returning, leaving).
-- Outside a session (idle, connecting to one, failed, closed) the name is forgotten. phases: the
-- native.net_phases table.
function M.keepsName(phase, phases)
    return phase ~= nil
        and phase ~= phases.idle
        and phase ~= phases.connecting
        and phase ~= phases.failed
        and phase ~= phases.closed
end

-- Item 9, the host in the lobby: whether a guest seat is sent the name on this poll. sent: what the
-- seat was last sent in this lobby ({ name, at }) or nil.
function M.nameDue(sent, name, atMs)
    return name ~= nil and (not sent or sent.name ~= name or atMs - sent.at >= NAME_RESEND_MS)
end

function M.countdownLine(chinese, seconds)
    if not seconds or seconds <= 0 then
        return nil
    end
    return chinese and string.format("%d 秒后自动开局", seconds)
        or string.format("Auto-start in %ds", seconds)
end

-- Wiring --------------------------------------------------------------------------------------

local PHASE = native.net_phases and native.net_phases() or {}
local hosting = false -- the newest poll said this process hosts the session
local seats = {} -- see M.guestsDown
local connectedNow = 0 -- the session's connected mask at the newest poll (item 3)
local inputs = {} -- [slot] = { sequence, changedAt }
local downSince, ended = nil, false -- frame every guest was first down; the run end began
local muteUntil = nil -- ms: seat 0's death sounds are not passed on before this
local killedAt = nil -- { room, x, y }: where seat 0 was killed (its death effects are removed)
local seat0Room = nil -- seat 0's room index, from its own update (item 8)
local DEATH_EFFECT_RADIUS = 60
local ending = nil -- { at = time of MC_POST_GAME_END, tried = time of the last exit attempt }
local lobby, lastPhase = nil, nil
local pending = nil -- { action, value }: a lobby command for the next poll
local silentNow = {} -- [slot] = true while silent (for the log)
local hostCountdown, guestCountdown = 0, 0 -- whole seconds left in the lobby countdown
local hostStarting, guestState = false, 0 -- everyone ready, starting now; the guest's 0x80 state
local guestName = nil -- the server name a guest was sent (kind 0x81)
local named = 0 -- the host: guest seats (bit mask) that have the name and are still connected

-- Item 11: the running mode decides when its run ends (its players die and come back).
function M.modeHoldsRunEnd()
    local modules = rawget(_G, "_IsaacLanModules")
    local mode = type(modules) == "table" and modules["netfix/active-mode"]
    return type(mode) == "table" and type(mode.holdsRunEnd) == "function" and mode.holdsRunEnd()
end

-- Item 2, for the active mode: this guest's input is silent now.
function M.inputSilent(seat)
    return silentNow[seat] == true
end

local function playerOf(seat)
    local ok, heads = pcall(native.rooms_heads)
    local index = ok and type(heads) == "table" and heads[tostring(seat)]
    return index and Isaac.GetPlayer(index) or nil
end
-- The seat of a player entity in the current room's scope. native.player_owner can answer -1
-- inside damage callbacks (outer docs, run 20261203-185724), so compare with each seat's player.
local function seatOf(player)
    for seat = 0, (native.max_players or 10) - 1 do
        local p = playerOf(seat)
        if p and GetPtrHash(p) == GetPtrHash(player) then
            return seat
        end
    end
    return -1
end

-- Item 10: the seat each current player belongs to (index 0 .. n - 1 of Isaac.GetPlayer): the owner
-- native.player_owner reports (seat + 1), else the seat whose head native.rooms_heads names it
-- (a guest's first native player has no owner yet at a run start, but is seat 0's head already).
local function playerSeats()
    local players, seatsOf = {}, {}
    local okHeads, heads = pcall(native.rooms_heads)
    local byIndex = {}
    if okHeads and type(heads) == "table" then
        for seat, index in pairs(heads) do
            byIndex[index] = tonumber(seat)
        end
    end
    for index = 0, Game():GetNumPlayers() - 1 do
        local p = Isaac.GetPlayer(index)
        if p then
            local ok, owner = pcall(native.player_owner, p)
            players[#players + 1] = p
            seatsOf[#seatsOf + 1] = M.playerSeat(ok and owner, byIndex[index])
        end
    end
    return players, seatsOf
end

-- Item 10, pure: a player's seat from its owner (seat + 1; anything else = not assigned) or, without
-- one, from the heads map; nil when neither says.
function M.playerSeat(owner, headSeat)
    local max = native.max_players or 10
    if math.type(owner) == "integer" and owner >= 1 and owner <= max then
        return owner - 1
    end
    return headSeat
end

local function hideSpectators()
    local roster = rawget(_G, "_NetfixRoster")
    if not roster or not native.player_owner then
        return
    end
    local hidden = roster.hidden()
    if hidden == 0 then
        return
    end
    local players, seatsOf = playerSeats()
    for i, p in ipairs(players) do
        local seat = seatsOf[i]
        if seat and not roster.shown(seat, hidden) and p.Visible then
            p.Visible = false
            count("spectator_hidden")
            if HOST_ROLE and hosting then
                p.EntityCollisionClass = EntityCollisionClass.ENTCOLL_NONE
            end
        end
    end
end
for _, callback in ipairs({
    "MC_POST_NEW_ROOM",
    "MC_POST_NEW_LEVEL",
    "MC_POST_GAME_STARTED",
    "MC_POST_PLAYER_INIT",
    "MC_POST_RENDER",
}) do
    Isaac.AddCallback(owner, ModCallbacks[callback], function()
        guarded("spectator", hideSpectators)
    end)
end

local emptyState, emptyKill = nil, false -- M.emptyRun state; seat 0 is to be killed (item 6)

local function reset()
    seats, inputs, silentNow = {}, {}, {}
    downSince, ended, ending, muteUntil, killedAt = nil, false, nil, nil, nil
    emptyState, emptyKill = nil, false
end

-- Item 6: watch the connected mask while a run is in progress (not after its end began).
local function observeEmpty(status, at)
    if ended or ending then
        return
    end
    local grace = M.emptyRunGrace(rawget(_G, "_NetfixDedicatedEmptyRunGraceMs"))
    local before = emptyState
    local event
    emptyState, event = M.emptyRun(emptyState, status.connected, at, grace)
    if event == "start" then
        count("empty_run_grace")
        log("EMPTY_RUN grace_started grace_ms=" .. grace)
    elseif event == "cancel" then
        count("empty_run_back")
        log(
            "EMPTY_RUN grace_cancelled after_ms="
                .. (at - before.since)
                .. " connected="
                .. tostring(status.connected)
        )
    elseif event == "expire" then
        count("empty_run_end")
        emptyKill = true
        log("EMPTY_RUN grace_expired after_ms=" .. (at - emptyState.since) .. " ending the run")
    end
end

-- Leave the native ending / death screen through native.net_engine_exit(0) once `delay` ms passed.
local function leaveEnding(at, delay)
    if not ending or ending.done or at - ending.at < delay then
        return
    end
    if at - ending.at > EXIT_GIVE_UP_MS then
        ending.done = true
        log("EXIT gave_up")
    elseif not ending.tried or at - ending.tried >= EXIT_RETRY_MS then
        ending.tried = at
        if native.net_engine_exit and native.net_engine_exit(0) then
            ending.done = true
            count("exit")
            log("EXIT requested after_ms=" .. (at - ending.at))
        end
    end
end

-- Item 9 during a run: a guest seat that joins the connected mask (back after its old connection
-- was removed) is sent the name; a seat that leaves the mask is sent it again when it is back.
local function nameRejoined(connected)
    named = named & connected
    local name = netfix.send and M.serverName(rawget(_G, "_NetfixServerName"))
    if not name then
        return
    end
    for seat = 1, (native.max_players or 10) - 1 do
        local bit = 1 << seat
        if
            connected & bit ~= 0
            and named & bit == 0
            and netfix.send(seat, NAME_KIND, name, true)
        then
            named = named | bit
            count("name_sent")
            log("NAME sent seat=" .. seat .. " rejoined")
        end
    end
end

local function observeRunning(status)
    local at = now()
    nameRejoined(connectedNow)
    for slot = 1, (status.players or 0) - 1 do
        local sequence = netfix.sequence and netfix.sequence(slot)
        local entry = inputs[slot]
        if sequence ~= nil and (not entry or entry.sequence ~= sequence) then
            inputs[slot] = { sequence = sequence, changedAt = at }
            if silentNow[slot] then
                silentNow[slot] = nil
                log("INPUT_BACK slot=" .. slot)
            end
        elseif entry and M.silent(entry.changedAt, at) and not silentNow[slot] then
            silentNow[slot] = true
            count("silent")
            log("SILENT slot=" .. slot .. " ms=" .. (at - entry.changedAt))
        end
    end
    observeEmpty(status, at)
    leaveEnding(at, EXIT_DELAY_MS)
end

local function observeLobby(status, entered)
    if entered then
        lobby = { polls = 0, sentBySeat = {}, nameBySeat = {} }
        hostCountdown, hostStarting = 0, false
        reset()
        log("LOBBY players=" .. tostring(status.players))
    end
    lobby.polls = lobby.polls + 1
    local floors = lobby.joinFloors or 0
    local action, value, seconds, starting =
        M.lobbyAction(status, lobby, tonumber(rawget(_G, "_NetfixDedicatedMinPlayers")), now())
    hostCountdown, hostStarting = seconds or 0, starting == true
    if (lobby.joinFloors or 0) > floors then
        count("countdown_join_floor")
        log("COUNTDOWN join players=" .. tostring(status.players) .. " seconds=" .. hostCountdown)
    end
    lobby.sentBySeat = lobby.sentBySeat or {}
    lobby.nameBySeat = lobby.nameBySeat or {}
    if netfix.send then
        local payload = M.encodeCountdown(hostCountdown, hostStarting)
        local name = M.serverName(rawget(_G, "_NetfixServerName"))
        local atMs = now()
        named = 0
        for seat = 1, (status.players or 0) - 1 do
            -- Sent at least once per lobby: a guest still holding "starting now" from the last
            -- lobby (it had no reason to clear it during the run) is told what is true now.
            if lobby.sentBySeat[seat] ~= payload then
                if netfix.send(seat, COUNTDOWN_KIND, payload, true) then
                    lobby.sentBySeat[seat] = payload
                    count("countdown_sent")
                end
            end
            local sent = lobby.nameBySeat[seat]
            if M.nameDue(sent, name, atMs) and netfix.send(seat, NAME_KIND, name, true) then
                if not sent then
                    log("NAME sent seat=" .. seat .. " lobby")
                end
                lobby.nameBySeat[seat] = { name = name, at = atMs }
                count("name_sent")
            end
            if lobby.nameBySeat[seat] then
                named = named | (1 << seat)
            end
        end
        for seat = (status.players or 0), (native.max_players or 10) - 1 do
            lobby.sentBySeat[seat], lobby.nameBySeat[seat] = nil, nil
        end
    end
    local fix, fixValue = nil, nil
    if action ~= "choose" then
        local roster = rawget(_G, "_NetfixRoster")
        local challenges = (status.challenge or 0) ~= 0
            and native.net_challenges
            and native.net_challenges()
        fix, fixValue = M.offerAction(
            status,
            roster,
            native.net_room_options and native.net_room_options(),
            challenges and challenges[tostring(status.challenge)]
        )
    end
    if not fix and action ~= "choose" and native.net_challenges then
        local mode = rawget(_G, "_NetfixServerMode")
        local modeFix, modeValue = M.modeAction(status, mode, mode and native.net_challenges())
        if modeFix == "wait" then
            if lobby.modeWait ~= modeValue then
                lobby.modeWait = modeValue
                count("mode_wait")
                log("MODE_WAIT mode=" .. tostring(mode) .. " reason=" .. modeValue)
            end
            action = nil -- no start while the server's mode is not selected
        elseif modeFix then
            lobby.modeWait = nil
            fix, fixValue = modeFix, modeValue
        end
    end
    if fix then
        -- Never start with such a rule on: the fix goes first, the start follows on a later poll.
        if not lobby.fixed or lobby.polls - lobby.fixed >= CHOOSE_EVERY then
            lobby.fixed = lobby.polls
            pending = { fix, fixValue }
            count("offer_fix")
            log("OFFER_FIX " .. fix .. "=" .. fixValue)
        end
    elseif action == "choose" then
        lobby.chose = lobby.polls
        pending = { action, value }
    elseif action == "start" then
        lobby.started = lobby.polls
        pending = { action, value }
    end
end

local function observe(status)
    hosting = status.hosting == 1
    connectedNow = math.type(status.connected) == "integer" and status.connected or 0
    local phase = status.phase
    local entered = phase ~= lastPhase
    lastPhase = phase
    if not hosting then
        hostCountdown, hostStarting = 0, false
        return
    end
    if phase == PHASE.lobby then
        observeLobby(status, entered)
    else
        hostCountdown, hostStarting = 0, false
        if phase == PHASE.running then
            observeRunning(status)
        end
    end
end

local function runPending()
    if not pending or not rawget(_G, "_IsaacLanCommand") then
        return
    end
    local action, value = pending[1], pending[2]
    pending = nil
    local ok, err = pcall(_IsaacLanCommand, action, value)
    count(action)
    log(
        string.format(
            "LOBBY_%s value=%s ok=%s%s",
            action:upper(),
            value,
            tostring(ok),
            ok and "" or (" " .. tostring(err))
        )
    )
end

if HOST_ROLE then
    -- Every frame (menus and runs): upstream's _IsaacLanFrame polls the session through native.net_poll.
    local poll = native.net_poll
    native.net_poll = function(...)
        guarded("pending", runPending)
        local status = poll(...)
        if type(status) == "table" then
            guarded("observe", observe, status)
            -- Item 7: upstream's votes take "everyone" from this mask (runtime/restart.lua,
            -- runtime/animation_skip.lua); the roster view leaves seat 0 out.
            local roster = rawget(_G, "_NetfixRoster")
            if hosting and roster and math.type(status.connected) == "integer" then
                status.connected = roster.members(status.connected)
            end
        end
        return status
    end

    -- Seat 0 sends neutral input: the capture keeps its side effects (edges consumed, filters), the
    -- bytes are replaced by zero bytes of the same length (InputFrame: all values 0, no pointer).
    local gate = native.net_gate
    native.net_gate = function(capture, ...)
        local function neutral()
            local bytes = capture()
            if hosting and type(bytes) == "string" then
                return string.rep("\0", #bytes)
            end
            return bytes
        end
        return gate(neutral, ...)
    end

    local function host()
        local ok, info = pcall(native.api_info)
        return hosting and ok and type(info) == "table" and info.authority == 1
    end

    -- Item 3: seat 0's own death is not heard by the guests (see the header).
    local soundEvents = native.sound_events
    native.sound_events = function(...)
        local bytes, levels = soundEvents(...)
        if muteUntil then
            if now() > muteUntil then
                muteUntil = nil
            else
                local dropped
                bytes, dropped = M.withoutDeathSounds(bytes)
                if dropped > 0 then
                    count("seat0_death_sounds_dropped")
                end
            end
        end
        return bytes, levels
    end

    local function currentRoom()
        return Game():GetLevel():GetCurrentRoomIndex()
    end

    local function kill(player, line)
        ended = true
        count("run_end")
        log(line)
        muteUntil = now() + SEAT0_DEATH_MUTE_MS
        killedAt = { room = currentRoom(), x = player.Position.X, y = player.Position.Y }
        player:Kill()
    end

    -- Item 3: effects of seat 0's death (lab: a visible EffectVariant.BLOOD_SPLAT at its spot).
    Isaac.AddCallback(owner, ModCallbacks.MC_POST_EFFECT_INIT, function(_, effect)
        guarded("effect", function()
            if not killedAt or not muteUntil or currentRoom() ~= killedAt.room then
                return
            end
            local dx, dy = effect.Position.X - killedAt.x, effect.Position.Y - killedAt.y
            if dx * dx + dy * dy <= DEATH_EFFECT_RADIUS * DEATH_EFFECT_RADIUS then
                effect.Visible = false
                effect:Remove()
                count("seat0_death_effects_removed")
            end
        end)
    end)

    -- Item 8: an enemy that targets seat 0 goes for the nearest living guest in its room instead.
    local function nearestGuest(npc, seat0)
        local best, bestDistance = nil, nil
        for index = 0, Game():GetNumPlayers() - 1 do
            local p = Isaac.GetPlayer(index)
            if
                p
                and GetPtrHash(p) ~= GetPtrHash(seat0)
                and not p:IsDead()
                and not p:IsCoopGhost()
            then
                local dx, dy = p.Position.X - npc.Position.X, p.Position.Y - npc.Position.Y
                local distance = dx * dx + dy * dy
                if not bestDistance or distance < bestDistance then
                    best, bestDistance = p, distance
                end
            end
        end
        return best
    end
    Isaac.AddCallback(owner, ModCallbacks.MC_NPC_UPDATE, function(_, npc)
        if not hosting or seat0Room == nil or currentRoom() ~= seat0Room then
            return
        end
        guarded("npc", function()
            local target = npc:GetPlayerTarget()
            local player = target and target:ToPlayer()
            if not player or player.Visible then
                return -- seat 0 is the invisible one; a guest is visible
            end
            local seat0 = playerOf(0)
            if not seat0 or GetPtrHash(player) ~= GetPtrHash(seat0) then
                return
            end
            local guest = nearestGuest(npc, seat0)
            if guest then
                npc.Target = guest
                count("npc_retargeted")
            end
        end)
    end)

    local function seatUpdate(player)
        if not host() then
            return
        end
        local seat = seatOf(player)
        if seat < 0 then
            return
        end
        local frame = Game():GetFrameCount()
        seats[seat] = {
            frame = frame,
            ghost = player:IsCoopGhost(),
            dead = player:IsDead(),
            lives = player:GetExtraLives(),
        }
        if seat ~= 0 then
            return
        end
        seat0Room = currentRoom()
        -- Both updates: MC_POST_PLAYER_UPDATE also runs during its death animation, which would
        -- make it visible again.
        player.Visible = false
        player.EntityCollisionClass = EntityCollisionClass.ENTCOLL_NONE
        local guests, down = M.guestsDown(seats, connectedNow)
        if guests > 0 and down == guests and not M.modeHoldsRunEnd() then
            downSince = downSince or frame
        else
            downSince = nil
        end
        if downSince and frame - downSince + 1 >= END_FRAMES and not ended then
            kill(
                player,
                "RUN_END guests=" .. guests .. " connected=" .. connectedNow .. " frame=" .. frame
            )
        elseif emptyKill and not ended then
            kill(player, "RUN_END empty frame=" .. frame)
        end
    end
    Isaac.AddCallback(owner, ModCallbacks.MC_POST_PEFFECT_UPDATE, function(_, player)
        guarded("player", seatUpdate, player)
    end)
    -- Runs for a dead player too (MC_POST_PEFFECT_UPDATE stops until the co-op ghost appears).
    Isaac.AddCallback(owner, ModCallbacks.MC_POST_PLAYER_UPDATE, function(_, player)
        guarded("player", seatUpdate, player)
    end)

    Isaac.AddCallback(owner, ModCallbacks.MC_ENTITY_TAKE_DMG, function(_, entity)
        local blocked = guarded("damage", function()
            if not host() then
                return false
            end
            local player = entity:ToPlayer()
            local seat = player and seatOf(player) or -1
            if seat == 0 and not ended then
                count("seat0_damage_blocked")
                return true
            end
            if seat > 0 and silentNow[seat] then
                count("silent_damage_blocked")
                return true
            end
            return false
        end)
        if blocked then
            return false
        end
    end, EntityType.ENTITY_PLAYER)

    Isaac.AddCallback(owner, ModCallbacks.MC_POST_GAME_STARTED, function()
        reset()
    end)
end

-- Guest role: after a game over in the session of a host that announced dedicated_host, leave the
-- death screen. The poll wrap is installed only then and removed once the guest has left.
local guestPoll = nil
local function guestLeave()
    local original = native.net_poll
    if guestPoll or type(original) ~= "function" then
        return
    end
    guestPoll = function(...)
        local status = original(...)
        guarded("guest", function()
            if type(status) == "table" and status.phase == PHASE.running then
                leaveEnding(now(), GUEST_EXIT_DELAY_MS)
            end
            if
                (ending and ending.done)
                or (type(status) == "table" and status.phase ~= PHASE.running)
            then
                if native.net_poll == guestPoll then
                    native.net_poll = original
                end
                guestPoll = nil
            end
        end)
        return status
    end
    native.net_poll = guestPoll
end

if GUEST_ROLE and type(netfix.on) == "function" then
    netfix.on(COUNTDOWN_KIND, function(slot, bytes)
        if slot == 0 then
            local seconds, state = M.decodeCountdown(bytes)
            if seconds ~= nil then
                guestCountdown, guestState = seconds, state
                count("countdown_received")
            end
        end
    end)
    netfix.on(NAME_KIND, function(slot, bytes)
        if slot == 0 then
            local name = M.serverName(bytes)
            if name ~= guestName then
                log("NAME received bytes=" .. #bytes)
            end
            guestName = name
            count("name_received")
        end
    end)
end

-- For netfix/ui (switch ui): what the lobby countdown says on this end and the server's name.
-- Returns { state = 0 none / 1 counting / 2 starting now, seconds, name } in the lobby of a dedicated
-- session (this process is the dedicated host, or its host announced dedicated_host), else nil.
function M.lobbyState()
    if GUEST_ROLE and not hosting and netfix.dispatch then
        netfix.dispatch()
    end
    local statusFn = rawget(_G, "_IsaacLanStatus")
    local status = type(statusFn) == "function" and statusFn() or nil
    if type(status) ~= "table" or status.phase ~= PHASE.lobby then
        guestCountdown, guestState = 0, 0
        -- Kept through the run and the way back to the lobby (the host's 0x81 can arrive while this
        -- end still says "returning"); a new session learns its own name.
        if type(status) ~= "table" or not M.keepsName(status.phase, PHASE) then
            guestName = nil
        end
        return nil
    end
    if HOST_ROLE and status.hosting == 1 then
        local state = hostCountdown > 0 and 1 or (hostStarting and 2 or 0)
        return {
            state = state,
            seconds = hostCountdown,
            name = M.serverName(rawget(_G, "_NetfixServerName")),
        }
    elseif GUEST_ROLE and status.hosting ~= 1 and netfix.announced("dedicated_host") then
        return { state = guestState, seconds = guestCountdown, name = guestName }
    end
    return nil
end

-- For netfix/ui: ms until this guest leaves its death screen for the lobby (item 4 of the guest
-- role), or nil when it is not waiting to.
function M.guestExitRemaining()
    if not (GUEST_ROLE and ending) or ending.done or hosting then
        return nil
    end
    return math.max(0, GUEST_EXIT_DELAY_MS - (now() - ending.at))
end

local countdownInk
local function drawCountdown(text, chinese)
    if GUEST_ROLE and not hosting and netfix.dispatch then
        netfix.dispatch()
    end
    local statusFn = rawget(_G, "_IsaacLanStatus")
    local status = type(statusFn) == "function" and statusFn() or nil
    if type(status) ~= "table" or status.phase ~= PHASE.lobby then
        guestCountdown = 0
        return
    end
    local seconds = 0
    if HOST_ROLE and status.hosting == 1 then
        seconds = hostCountdown
    elseif GUEST_ROLE and status.hosting ~= 1 and netfix.announced("dedicated_host") then
        seconds = guestCountdown
    end
    local line = M.countdownLine(chinese, seconds)
    if line then
        countdownInk = countdownInk or KColor(0.45, 0.27, 0.06, 0.90)
        text(line, 6, 16, 10, countdownInk)
    end
end
_G._NetfixMenuExtra = function(text, chinese)
    guarded("menu", drawCountdown, text, chinese)
end

Isaac.AddCallback(owner, ModCallbacks.MC_POST_GAME_END, function(_, gameOver)
    if HOST_ROLE and hosting then
        ending = { at = now() }
        log("GAME_END game_over=" .. tostring(gameOver))
    elseif GUEST_ROLE and gameOver and not hosting and netfix.announced("dedicated_host") then
        ending = { at = now() }
        log("GUEST_GAME_END")
        guestLeave()
    end
end)

log("LOADED host_role=" .. tostring(HOST_ROLE) .. " guest_role=" .. tostring(GUEST_ROLE))
return M
