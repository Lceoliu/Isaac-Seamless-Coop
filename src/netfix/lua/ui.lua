-- netfix switch `ui` (outer docs/DESIGN_UI.md sections 2, 4.1, 4.3, 4.4, 4.5, 5): our screens.
--
--   * The language setting applies to the entire menu and HUD; Auto follows the game.
--     Upstream's Repentance+ menu is always Chinese (presentation/menu.lua passes no language with a
--     native lobby) and its network errors are always English; under this switch the menu's
--     translator becomes ours (seam S83): our changes from netfix/strings.lua, then upstream's own
--     Chinese error table or English table (presentation/menu_locale.lua).
--   * Online page (4.1, seam S82): "Continue: <last server>" (selected first; joins), "LAN and
--     Servers", "Steam", "Official", "Back". In a room the rows that would leave it (Official, Steam)
--     and Continue are not offered; Official is not offered while one of our joins is under way
--     either (STEAM_PATH 9.2). The version moves to the canvas's bottom right as "<name> <N>".
--   * Connecting and failures (4.3): "Connecting to <address>..." over a Cancel row; a failure is two
--     sentences inside the paper in a smaller size (what happened, what to do), the last row where it
--     is without them; a lost host offers Reconnect / Leave. A Steam session's failures never speak
--     of an address. What ended a guest's session (the host left, removed while loading, could not
--     start loading, lost) stays on the LAN or Steam page after the game is back in the menu, until
--     Back or the next join (STEAM_PATH 8.5).
--   * The host in a run: a strip naming the guests it still waits for to load, then who left without
--     loading (STEAM_PATH 9.1). The host's Start row says "You're not ready" for the host itself and
--     "Ready to start" once it can be used.
--   * Lobby (4.4): the paper's title (the server's name, "Dedicated Server", or "P1's Room"); the local
--     card's name in amber and "You" by its P tab; ping over 120 ms in a card's lower right; a small strip under the title
--     with the countdown and who is not ready, or "Starting now"; why Start Game is greyed out; the
--     address line; Back asks Stay / Leave; after a game over on a dedicated server a strip says when
--     the death screen returns to the lobby.
--   * In a run (4.5): a number over each teammate's HUD panel (3 s after a new floor or room, always
--     while the map key is held) and the latency when over 120 ms; the players' minimap marks in the
--     game's own art; chat prefixes and a panel clear of the lower left HUD panel; the pause banner
--     and, for the others, a greyed Resume row and who can resume; the vote ring's line and who has
--     not voted; a strip while the next floor loads; a strip while the local player waits to revive.
--
-- Display only: nothing is sent; the switch is local (core/netfix/features.h localOnly). With the
-- switch off this module defines nothing and every screen is upstream's. Upstream files call it
-- through the global _NetfixUi at seams S39, S73, S77, S82-S94 (client/netfix/seams.toml), each one call
-- that falls back to upstream's own code when the global is missing. It wraps native.net_join to know
-- the address being joined and native.net_steam to know a Steam room replaced it (netfix/README.md,
-- "runtime wraps"). The last joined server is kept in our
-- own file through native.netfix.last_server / remember_server (address and name only).
local native = _IsaacLan
local netfix = native and native.netfix
local modules = rawget(_G, "_IsaacLanModules") or {}
local M = {}
local STRINGS = modules["netfix/strings"] or {}
local roster = modules["netfix/roster"]
local endpoint = modules["core/endpoint"]
M.STRINGS = STRINGS

local PING_SHOWN_MS = 120 -- DESIGN_UI 4.4, 4.5: a ping is shown above this
local PAPER_CENTER, PAPER_TEXT = 110, 156 -- left paper: centre of its text, widest line
local PAPER_BOTTOM = 222 -- last y a line of the left paper may start at
local LINE = 12 -- small font line height
-- A failure's lines in the paper: one size under the small font (12 px a CJK character at its own
-- size, so the longest Chinese line, 17 characters, needs 0.75 to fit the paper's 156).
local NOTE_SCALE = 0.75
local NOTE_LINE = 11 -- their line height
local TOP_LINES_Y = 80 -- first message line under the paper's title
local MIN_ROW_GAP = 16 -- closest rows may come while the paper also holds a failure's lines
local NOTE_STRIP_Y = 253 -- a failure's own strip under the paper when the paper has no room
local NOTE_STRIP_TEXT = 300 -- its widest line (the small font at its own size)
local STRIP_Y = 92 -- centre of the countdown strip under the title
local STRIP_ROWS = 18 -- rows move down this much under the strip
local STRIP_WIDTH = 164 -- widest strip: the left paper's width
local CARD_TAG_RIGHT, CARD_TAG_Y = 44, 9 -- "You" ends left of a card's P tab (onlinelobby layer 36)
local CANVAS_W, CANVAS_H = 480, 270

-- Pure parts (tests/netfix/ui_test.lua) ------------------------------------------------------------

-- "zh" for a Chinese game, "en" for every other language (DESIGN_UI P4).
function M.language(value)
    return value == "zh" and "zh" or "en"
end

-- The text of a key in a language, formatted. A key missing from a copy falls back to English,
-- then to the key (tests make sure neither happens).
function M.text(lang, key, ...)
    local copy = STRINGS[lang] or STRINGS.en or {}
    local value = copy[key] or (STRINGS.en or {})[key] or key
    if select("#", ...) == 0 then
        return value
    end
    return string.format(value, ...)
end
local T = M.text

-- Our version number from the session version ("0.13.1+netfix.16" -> "16"); nil for other builds.
function M.versionNumber(version)
    if type(version) ~= "string" then
        return nil
    end
    local release = version:match("^(%d+%.%d+%.%d+)%+coop%.%d+$")
    return release and ("v" .. release) or version:match("%+netfix%.([%w%-]+)$")
end

local function shownSeats(status, hidden)
    local seats = {}
    for seat = 0, math.max(0, (status.players or 0)) - 1 do
        if not roster or roster.shown(seat, hidden) then
            seats[#seats + 1] = seat
        end
    end
    return seats
end
local function label(seat, hidden)
    local number = roster and roster.number(seat, hidden) or seat + 1
    return "P" .. tostring(number)
end
M.shownSeats, M.seatLabel = shownSeats, label

-- Shown seats that are not ready, as "P2", "P3" (roster numbering: a dedicated server's seat 0 is not
-- a player, so the first guest is P1).
function M.waitingFor(status, hidden)
    local waiting = {}
    for _, seat in ipairs(shownSeats(status, hidden)) do
        if status["ready" .. seat] ~= 1 then
            waiting[#waiting + 1] = label(seat, hidden)
        end
    end
    return waiting
end

-- The lobby strip (DESIGN_UI 4.4): state 1 = counting down `seconds`, 2 = everyone ready, starting.
function M.countdownText(lang, state, seconds, status, hidden)
    if state == 2 then
        return T(lang, "starting")
    end
    if state ~= 1 or not seconds or seconds <= 0 then
        return nil
    end
    local waiting = M.waitingFor(status, hidden)
    if #waiting == 0 then
        return T(lang, "countdown", seconds)
    elseif #waiting > 2 then
        return T(lang, "countdown_many", seconds, #waiting)
    end
    return T(lang, "countdown_waiting", seconds, table.concat(waiting, T(lang, "list_separator")))
end

-- Why "Start Game" is greyed out (the host's lobby): missing players, or who is not ready. nil when
-- nothing is missing. required: the challenge's player count (0 = any number from 2). self: the
-- seat of the one reading it (the host); when that seat is not ready the reason says "You're not
-- ready" (the host sees itself as P1, STEAM_PATH 9.1).
function M.startReason(lang, status, hidden, required, self)
    local seats = shownSeats(status, hidden)
    required = required or 0
    if required > 0 then
        if #seats < required then
            return T(lang, "missing_players", required - #seats)
        elseif #seats > required then
            return nil -- the row itself says how many players the challenge needs
        end
    elseif #seats < 2 then
        return T(lang, "missing_players", 2 - #seats)
    end
    local waiting, mine = {}, false
    for _, seat in ipairs(seats) do
        if status["ready" .. seat] ~= 1 or status["eligible" .. seat] == false then
            waiting[#waiting + 1] = label(seat, hidden)
            mine = mine or seat == self
        end
    end
    if #waiting == 0 then
        return nil
    elseif mine then
        return T(lang, "not_ready_self")
    end
    -- Second value: the short form, for when the names do not fit next to the row.
    return T(lang, "not_ready", table.concat(waiting, T(lang, "list_separator"))),
        #waiting > 1 and T(lang, "not_ready_count", #waiting) or nil
end

-- The note right of the host's Start row: why it is grey, or, once it can be used, that the run can
-- start (an ordinary host only: a dedicated server starts by itself). Returns the text, its short
-- form and whether it is the "can start" note. Starting stays manual.
function M.startNote(lang, enabled, status, hidden, required)
    if enabled then
        if (hidden or 0) & 1 ~= 0 then
            return nil
        end
        return T(lang, "start_ready"), nil, true
    end
    local reason, short = M.startReason(lang, status, hidden, required, status.slot or 0)
    return reason, short, false
end

-- One of our joins is under way: a Steam room operation (status.steamBusy), a Steam invite being
-- handled (status.steamInvite), or a connection being made. phases: native.net_phases().
function M.joining(status, phases)
    phases = phases or M.PHASES or {}
    return status.steamBusy == true
        or status.steamInvite ~= nil
        or (status.phase ~= nil and status.phase == phases.connecting)
end

-- The paper's title in the lobby: the dedicated server's name, "Dedicated Server", or "P1's Room".
function M.roomTitle(lang, hidden, serverName)
    if (hidden or 0) & 1 ~= 0 then
        return serverName or T(lang, "dedicated_title")
    end
    return T(lang, "room_title", "P1")
end

-- Errors of the join attempt (net/session.cpp, net/udp_io.cpp). Upstream reports them in English.
local NO_ANSWER = {
    ["Host connection timed out"] = true,
    ["Handshake timed out"] = true,
    ["Cannot resolve host name to an IPv4/IPv6 address"] = true,
    ["Host name resolution timed out"] = true,
}
-- The failure netfix/session_guard.lua causes when a guest cannot start loading (its M.REASON, after
-- the prefix runtime/session.cpp bridgeFailure adds).
M.GUARD_FAILURE = "Game initialization failed: virtual input unavailable"
-- A Steam room's end: the room's owner left (net/steam_rooms.cpp), or the host's connection said so.
local STEAM_HOST_LEFT = { ["Steam 房主已离开"] = true, ["Peer left the session"] = true }
-- What went wrong, from the session's status: kind (timeout, version, foreign, build, game,
-- unverified, started, lost, host_left, host_left_steam, kicked, guard, other) and, for "version",
-- the two version numbers. attempt: the join this end made ({ target, reached = it got into the
-- room } for an address, { steam = true } for a Steam room); nil when this end did not join.
-- A Steam session (status.transport, or a Steam attempt) never gets an address kind (timeout, lost):
-- it has no address, and an earlier direct join's attempt says nothing about it (STEAM_PATH 3.3).
function M.failure(status, networkError, attempt)
    local compatibility = status.compatibilityError
    if type(compatibility) == "table" then
        local reason = compatibility.reason
        if reason == "version" then
            local mine = M.versionNumber(compatibility.localVersion)
            local theirs = M.versionNumber(compatibility.remoteVersion)
            if not theirs then
                return "foreign"
            elseif mine == theirs then
                return "build"
            end
            return "version", mine or "?", theirs
        elseif reason == "fingerprint" or reason == "protocol" then
            return "build"
        elseif reason == "luaRuntime" then
            return "game"
        end
        return "unverified"
    end
    local message = status.error
    if type(message) ~= "string" or message == "" then
        message = networkError
    end
    if type(message) ~= "string" or message == "" then
        return nil
    end
    if status.hosting ~= 1 then
        -- The host removed this guest after waiting for it to load (net/session.cpp, "Peer: ").
        if message:find("Player loading timed out", 1, true) then
            return "kicked"
        elseif message == M.GUARD_FAILURE then
            return "guard"
        end
    end
    if status.transport == "steam" or (attempt and attempt.steam) then
        if message:find("Only original players can rejoin", 1, true) then
            return "started"
        elseif STEAM_HOST_LEFT[message] and status.hosting ~= 1 then
            return "host_left_steam"
        end
        return "other", message
    end
    if not attempt then
        return "other", message
    end
    if message:find("Only original players can rejoin", 1, true) then
        return "started"
    elseif message == "Peer left the session" then
        return "host_left"
    elseif attempt.code ~= nil then
        if message:find("unknown or expired room", 1, true) then
            return "code_closed"
        elseif message:find("room full", 1, true) then
            return "code_full"
        elseif message:find("Direct and relay connections failed", 1, true) then
            return "code_routes_failed"
        elseif message:find("UDP direct connection failed", 1, true) then
            return "code_direct_failed"
        end
        return attempt.code == "" and "code_host" or "code_fail"
    elseif attempt.reached then
        return "lost"
    elseif NO_ANSWER[message] then
        return "timeout"
    end
    return "other", message
end

-- The lines a failure shows (DESIGN_UI 4.3): first what happened, then what to do. "lost" and
-- "host_left" have one line; their choices (Reconnect / Leave) are rows. translate: the menu's
-- translator, for "other".
function M.failureLines(lang, kind, a, b, target, translate)
    if kind == "timeout" then
        return { T(lang, "timeout_1", target or "?"), T(lang, "timeout_2") }
    elseif kind == "version" then
        local function parts(v)
            local x, y, z = tostring(v):match("^v(%d+)%.(%d+)%.(%d+)$")
            if x then
                return { tonumber(x), tonumber(y), tonumber(z), 0 }
            end
            return { 0, 0, 0, tonumber(v) or 0 } -- pre-release builds used a revision number
        end
        local left, right, newer = parts(a), parts(b), false
        for i = 1, 4 do
            if left[i] ~= right[i] then
                newer = left[i] > right[i]
                break
            end
        end
        return {
            T(lang, "version_1", a, b),
            newer and T(lang, "version_2_server", a) or T(lang, "version_2", b),
        }
    elseif kind == "lost" or kind == "host_left" then
        return { T(lang, kind .. "_1") }
    elseif kind == "other" then
        return { translate and translate(a) or a }
    elseif kind then
        return { T(lang, kind .. "_1"), T(lang, kind .. "_2") }
    end
    return {}
end

-- The line over upstream's Reconnect / Leave while a guest is recovering: what happened when it is
-- known (removed while loading, could not start loading), else "Lost the connection".
function M.recoveringLine(lang, status, attempt)
    local kind = M.failure(status, nil, attempt)
    if kind == "kicked" or kind == "guard" then
        return T(lang, kind .. "_1")
    end
    return T(lang, "lost_1")
end

-- The online page's first row (4.1): the server's name when it announced one, else its address.
function M.continueLabel(lang, record)
    return T(lang, "continue_row", (record.name ~= "" and record.name) or record.address)
end

-- The address line under the lobby (4.4). host: this end hosts; addresses: the frontend's local IPv4
-- list ("a / b"); port: the session's port; target: the address this guest joined.
-- A host shows at most FOOTER_ADDRESSES of its addresses, each once, private LAN ranges first (the
-- ones a friend on the same network can use).
local FOOTER_ADDRESSES = 2
local function private(address)
    local a, b = address:match("^(%d+)%.(%d+)%.")
    a, b = tonumber(a), tonumber(b)
    return a == 192 and b == 168 or a == 10 or (a == 172 and b and b >= 16 and b <= 31)
end
function M.footer(lang, hosting, addresses, port, target)
    if hosting then
        local seen, first, rest = {}, {}, {}
        for address in tostring(addresses or ""):gmatch("[^/%s]+") do
            if not seen[address] then
                seen[address] = true
                local bucket = private(address) and first or rest
                bucket[#bucket + 1] = address .. ":" .. tostring(port)
            end
        end
        for _, entry in ipairs(rest) do
            first[#first + 1] = entry
        end
        if #first == 0 then
            return nil
        end
        local list = {}
        for index = 1, math.min(#first, FOOTER_ADDRESSES) do
            list[index] = first[index]
        end
        return T(lang, "footer_host", table.concat(list, " / "))
    end
    return target and T(lang, "footer_guest", target) or nil
end

-- Greedy line breaking for the paper: at a space (English) or after a Chinese comma or colon when
-- that leaves a reasonably full line, else between any two characters; CJK punctuation never
-- starts a line.
local NO_START = { ["，"] = true, ["。"] = true, ["、"] = true, ["："] = true, ["…"] = true }
local BREAK_AFTER = { [" "] = true, ["，"] = true, ["、"] = true, ["："] = true, ["。"] = true }
local function lastBreak(line)
    local found
    for position, code in utf8.codes(line) do
        if BREAK_AFTER[utf8.char(code)] then
            found = position + #utf8.char(code) - 1
        end
    end
    return found
end
function M.wrap(value, width, measure)
    local lines, line = {}, ""
    for _, code in utf8.codes(value) do
        local character = utf8.char(code)
        local candidate = line .. character
        if line ~= "" and measure(candidate) > width and not NO_START[character] then
            local at = lastBreak(line)
            if character == " " then
                lines[#lines + 1], line = line, ""
            elseif
                at
                and at < #line
                and (line:sub(at, at) == " " or measure(line:sub(1, at)) >= width * 0.4)
            then
                lines[#lines + 1] = (line:sub(1, at):gsub(" $", ""))
                line = line:sub(at + 1) .. character
            elseif at == #line then
                lines[#lines + 1], line = (line:gsub(" $", "")), character
            else
                lines[#lines + 1], line = line, character
            end
        else
            line = candidate
        end
    end
    if line ~= "" then
        lines[#lines + 1] = line
    end
    return lines
end

-- Cut a text to a width with "…" (names in titles and rows).
function M.fit(value, width, measure)
    if not measure or measure(value) <= width then
        return value
    end
    local result = ""
    for _, code in utf8.codes(value) do
        local candidate = result .. utf8.char(code)
        if measure(candidate .. "…") > width then
            break
        end
        result = candidate
    end
    return result .. "…"
end

-- A single sheet beside the game's real minimap clip, including both clips
-- while the native small and large maps cross-fade. All units are HUD pixels.
local LIST_WIDTH, ROW_HEIGHT, LIST_INSET = 166, 16, 8
local HOLD_MS, NAME_REFRESH_MS = 250, 1000
function M.partyBounds(width, height, count, maps)
    local w, h = LIST_WIDTH, count * ROW_HEIGHT + 2 * LIST_INSET
    local x, y = (width - w) // 2, math.min(44, (height - h) // 2)
    local left, right, bottom = width, 0, 0
    for _, map in pairs(maps) do
        if map.alpha > 0 and map.bottom > y and map.top < y + h then
            left, right = math.min(left, map.left), math.max(right, map.right)
            bottom = math.max(bottom, map.bottom)
        end
    end
    local gap = 8
    if x + w + gap > left and x < right + gap then
        if left >= w + 2 * gap then
            x = math.floor(left - w - gap)
        elseif width - right >= w + 2 * gap then
            x = math.ceil(right + gap)
        elseif height - bottom >= h + 2 * gap then
            y = math.ceil(bottom + gap)
        else
            return nil -- never obscure a full-width modded map
        end
    end
    return { x = x, y = y, width = w, height = h }
end

function M.wanBars(ms)
    if not ms or ms < 0 then
        return 0
    end
    if ms <= 60 then
        return 4
    end
    if ms <= 120 then
        return 3
    end
    if ms <= 200 then
        return 2
    end
    return 1
end

-- gfx/ui/coop menu.anm2: frame 0 is random, Esau shares Jacob's head.
-- Tainted characters start at 21; custom characters use the random portrait.
function M.headFrame(id)
    if not id or id < 0 or id > 40 then
        return 0
    end
    return id <= 19 and id + 1 or id
end

-- Transport slots can differ from seats after simultaneous joins or a rejoin.
local function pathKinds(stats, status)
    local byEndpoint, bySeat = {}, {}
    for id, mode in stats:gmatch('"(%d+)":%s*{%s*"Mode":%s*"([^"]+)"') do
        byEndpoint[tonumber(id)] = mode:match("^relay%-") and "relay"
            or mode:match("^direct%-") and "direct"
            or "probe"
    end
    if status.roomPeer0 == nil then
        return byEndpoint
    end
    for seat = 0, (status.players or 0) - 1 do
        bySeat[seat + 1] = byEndpoint[status["roomPeer" .. seat]]
    end
    return bySeat
end

function M.partyRows(status, mask, character, playerName, measure, paths, lang)
    local rows = {}
    for _, seat in ipairs(shownSeats(status, mask)) do
        if (status.connected & (1 << seat)) ~= 0 then
            local id = status["character" .. seat]
            local nickname = playerName(seat)
            local title = nickname ~= "" and nickname:gsub("%c", " ") or character(id)
            local kind = paths and paths[seat + 1]
            local suffix = kind and "  " .. T(lang, "path_" .. kind) or ""
            rows[#rows + 1] = {
                seat = seat,
                number = roster.number(seat, mask),
                head = M.headFrame(id),
                name = M.fit(title, LIST_WIDTH - 86 - measure(suffix), measure) .. suffix,
            }
        end
    end
    return rows
end

-- A failure's lines (DESIGN_UI 4.3), wrapped to the paper: { text, first = the "what happened" line }.
-- measure: the width of a text in the note's font (the small font at NOTE_SCALE).
function M.noteLines(lines, measure, width)
    local wrapped = {}
    for index, line in ipairs(lines) do
        for _, part in ipairs(M.wrap(line, width or PAPER_TEXT, measure)) do
            wrapped[#wrapped + 1] = { text = part, first = index == 1 }
        end
    end
    return wrapped
end

-- Where the rows go under `count` note lines: the last row stays where it is without the note (so
-- the paper keeps its bottom margin) and the rows close up; returns the rows' start, their gap and
-- whether the note fits in the paper. When the rows would come closer than MIN_ROW_GAP the note
-- goes on its own strip under the paper and the rows stay where they are.
function M.noteLayout(count, rows, yStart, gap)
    local first = TOP_LINES_Y + count * NOTE_LINE + 4
    local last = yStart + math.max(0, rows - 1) * gap
    if rows <= 1 then
        return math.max(yStart, first), gap, true
    end
    local step = math.min(gap, math.floor((last - first) / (rows - 1)))
    if step < MIN_ROW_GAP then
        return yStart, gap, false
    end
    return last - (rows - 1) * step, step, true
end

-- In a run (DESIGN_UI 4.5) -----------------------------------------------------------------------

M.LABEL_MS, M.LABEL_FADE_MS = 3000, 500 -- a panel's number after a new floor or room, then a fade
M.FLOOR_SLOW_MS = 20000 -- the floor strip says the loading is slow after this
-- One colour per player number: the minimap dots, the panel numbers. P1-P4 are upstream's
-- minimap dot colours (bright versions of the outline colours, presentation/player_outlines.h),
-- P5-P10 the same for the other six outline colours. core/netfix/ui.h markColors is the same table.
M.PALETTE = {
    { 240, 75, 75 },
    { 86, 166, 255 },
    { 249, 219, 66 },
    { 94, 226, 112 },
    { 242, 140, 62 },
    { 178, 122, 238 },
    { 66, 212, 208 },
    { 238, 120, 182 },
    { 133, 199, 202 },
    { 219, 151, 108 },
}
-- The colour of player number n (1 = P1); never out of the table.
function M.playerColor(number)
    local n = math.type(number) == "integer" and number >= 1 and number or 1
    return M.PALETTE[(n - 1) % #M.PALETTE + 1]
end

-- A latency is shown when it is known and over 120 ms, or always while the map key is held.
function M.pingShown(ms, mapHeld)
    return math.type(ms) == "integer" and ms >= 0 and (mapHeld or ms > PING_SHOWN_MS)
end

-- How strongly a panel's number shows `since` ms after the last new floor or room (nil: never).
function M.labelAlpha(since, mapHeld)
    if mapHeld then
        return 1
    end
    if not since or since < 0 then
        return 0
    end
    if since <= M.LABEL_MS then
        return 1
    end
    return math.max(0, 1 - (since - M.LABEL_MS) / M.LABEL_FADE_MS)
end

-- What goes above each HUD panel: `huds` is native.presentation_player_huds() (seat -> anchor).
-- A teammate's panel gets its number (fading); every panel upstream gives a latency label (seats
-- from 1, connected) gets the latency when M.pingShown. Sorted by seat.
function M.panelLabels(lang, status, huds, hidden, mapHeld, since)
    local labels = {}
    local alpha = M.labelAlpha(since, mapHeld)
    for key, hud in pairs(huds or {}) do
        local seat = math.tointeger(tonumber(key))
        if seat and (not roster or roster.shown(seat, hidden)) then
            local entry = { seat = seat, x = hud.x, y = hud.y }
            if seat ~= status.slot and alpha > 0 then
                entry.number = roster and roster.number(seat, hidden) or seat + 1
                entry.label, entry.alpha = T(lang, "player", entry.number), alpha
            end
            local ms = status["network" .. seat]
            if
                seat > 0
                and ((status.connected or 0) >> seat) & 1 == 1
                and M.pingShown(ms, mapHeld)
                and (
                    not _IsaacLanModules
                    or not _IsaacLanModules["netfix/online_entry"]
                    or _IsaacLanModules["netfix/online_entry"].showPing()
                )
            then
                entry.ping = T(lang, "ping", ms)
            end
            if entry.label or entry.ping then
                labels[#labels + 1] = entry
            end
        end
    end
    table.sort(labels, function(a, b)
        return a.seat < b.seat
    end)
    return labels
end

-- The vote ring's line and who has not voted yet (DESIGN_UI 4.5): kind "restart" or "skip"; votes
-- and members are seat masks (runtime/restart.lua, runtime/animation_skip.lua).
function M.voteText(lang, kind, votes, members, hidden)
    local accepted, total, waiting = 0, 0, {}
    for seat = 0, (roster and roster.MAX or native.max_players) - 1 do
        if ((members or 0) >> seat) & 1 == 1 then
            total = total + 1
            if ((votes or 0) >> seat) & 1 == 1 then
                accepted = accepted + 1
            elseif not roster or roster.shown(seat, hidden) then
                waiting[#waiting + 1] = label(seat, hidden)
            end
        end
    end
    local line = T(lang, kind == "skip" and "vote_skip" or "vote_restart", accepted, total)
    if #waiting == 0 then
        return line
    end
    return line, T(lang, "vote_waiting", table.concat(waiting, T(lang, "list_separator")))
end

-- The pause banner, and the line a player who did not pause sees on the pause menu (nil for the
-- one who paused).
function M.pauseBanner(lang, number)
    return T(lang, "pause_banner", T(lang, "player", number))
end
function M.pauseWait(lang, status, hidden)
    if not status.prepared or (status.pause or 0) <= 0 then
        return nil
    end
    local owner = status.pauseOwner or 0
    if owner == (status.slot or 0) then
        return nil
    end
    return T(lang, "pause_wait", label(owner, hidden))
end

-- The floor strip `waited` ms into the wait (nil: no wait, or too short to show).
M.FLOOR_SHOW_MS = 500
function M.floorText(lang, waited)
    if not waited or waited < M.FLOOR_SHOW_MS then
        return nil
    end
    return T(lang, waited > M.FLOOR_SLOW_MS and "floor_slow" or "floor_loading")
end

-- The wait for the next floor: it starts when the floor changes within a run and ends when the
-- view moves again (the session's tick changes). On a guest the view stands still from the native
-- transition until the host's new floor arrives (lab, local: about 12 s; STATUS round 9 B: 11.9 to
-- 13.1 s); the frames go on, so the strip can count. Returns the ms waited so far (nil: no wait)
-- and true on the call where a wait ends.
function M.floorStep(state, runId, stage, tick, now)
    if state.run ~= runId then
        state.run, state.stage, state.wait = runId, stage, nil
        return nil
    end
    if stage ~= state.stage then
        state.stage, state.wait = stage, { since = now, tick = tick }
    elseif state.wait and tick ~= state.wait.tick then
        state.wait = nil
        return nil, true
    end
    return state.wait and (now - state.wait.since) or nil
end

-- The death strip (DESIGN_UI 4.5): the local player is down (dead or a co-op ghost) while a
-- teammate is still up; nil otherwise (everyone down: the run ends and the death screen shows).
-- modeText: a mode's own strip for a local player that is down.
function M.ghostText(lang, localDown, teammateUp, modeText)
    if localDown and modeText then
        return modeText
    end
    if localDown and teammateUp then
        return T(lang, "ghost_wait")
    end
    return nil
end

-- The host waiting for guests to load (STEAM_PATH 9.1: 60 s of a frozen screen, then upstream
-- removes the seat with "Player loading timed out"). mask: native.netfix.loading() (bit n = seat n
-- still loading); connected: the session's connected mask. A seat is listed once it has loaded for
-- LOADING_SHOW_MS. A seat that leaves the loading mask and the connected mask (in the same poll, or
-- within LOADING_GRACE_MS) is listed as gone for LOADING_GONE_MS; timedOut when it had been
-- loading for LOADING_TIMEOUT_MS (upstream's limit is 60 s). Returns waiting seats, gone seats and
-- whether any gone seat timed out.
M.LOADING_SHOW_MS, M.LOADING_GONE_MS = 1500, 5000
M.LOADING_TIMEOUT_MS, M.LOADING_GRACE_MS = 50000, 1000
function M.loadingStep(state, mask, connected, now)
    state.since, state.done, state.gone = state.since or {}, state.done or {}, state.gone or {}
    mask, connected = mask or 0, connected or 0
    local waiting, gone, timedOut = {}, {}, false
    for seat = 1, (roster and roster.MAX or native.max_players) - 1 do
        local bit = 1 << seat
        if mask & bit ~= 0 then
            state.since[seat] = state.since[seat] or now
            state.done[seat] = nil
            if now - state.since[seat] >= M.LOADING_SHOW_MS then
                waiting[#waiting + 1] = seat
            end
        elseif state.since[seat] then
            state.done[seat] = { at = now, waited = now - state.since[seat] }
            state.since[seat] = nil
        end
        local done = state.done[seat]
        if done then
            if now - done.at > M.LOADING_GRACE_MS then
                state.done[seat] = nil -- it loaded
            elseif connected & bit == 0 then
                state.gone[seat] = { at = now, timedOut = done.waited >= M.LOADING_TIMEOUT_MS }
                state.done[seat] = nil
            end
        end
        local entry = state.gone[seat]
        if entry then
            if now - entry.at < M.LOADING_GONE_MS then
                gone[#gone + 1] = seat
                timedOut = timedOut or entry.timedOut
            else
                state.gone[seat] = nil
            end
        end
    end
    return waiting, gone, timedOut
end
local function seatList(lang, seats, hidden)
    local labels = {}
    for index, seat in ipairs(seats) do
        labels[index] = label(seat, hidden)
    end
    return table.concat(labels, T(lang, "list_separator"))
end
-- "Waiting for P2 to load…" (nil: nobody to wait for).
function M.loadingText(lang, seats, hidden)
    if #seats == 0 then
        return nil
    end
    return T(lang, "loading_wait", seatList(lang, seats, hidden))
end
-- "P2 took too long to load and left the run" (nil: nobody left).
function M.loadingGoneText(lang, seats, timedOut, hidden)
    if #seats == 0 then
        return nil
    end
    return T(lang, timedOut and "loading_timeout" or "loading_left", seatList(lang, seats, hidden))
end

-- The chat's speaker prefix: our words for system lines, "P1：" for a player.
function M.speakerPrefix(lang, message, number)
    if message.command then
        return T(lang, "chat_system")
    elseif message.kind == "team" then
        return T(lang, "chat_speaker", T(lang, "player", number))
    end
    return ""
end

-- The chat panel's bounds (bridge/presentation/chat_layout.lua panel) moved up so its bottom stays
-- above every HUD panel in the screen's lower left half and that panel's number line.
M.PANEL_TOP = 16 -- a panel's anchor to the top of the line above it
function M.chatBounds(bounds, huds, width, height)
    local top
    for _, hud in pairs(huds or {}) do
        if hud.x < width / 2 and hud.y > height / 2 then
            local edge = hud.y - M.PANEL_TOP - 2
            top = top and math.min(top, edge) or edge
        end
    end
    if not top or bounds.bottom <= top then
        return bounds
    end
    local lift = bounds.bottom - top
    return {
        x = bounds.x,
        y = bounds.y - lift,
        width = bounds.width,
        height = bounds.height,
        bottom = bounds.bottom - lift,
    }
end

-- Lab knob, honoured only in the isolated lab profile (native.netfix.lab()): _NetfixLabKnobs.ui_language
-- stands in for Options.Language. Repentance+ takes its language from Steam (options.ini's Language
-- does not change it), and a lab must not change Steam's settings.
local function labLanguage()
    local knobs = rawget(_G, "_NetfixLabKnobs")
    if type(knobs) == "table" and knobs.ui_language and netfix and netfix.lab and netfix.lab() then
        return knobs.ui_language
    end
end
-- The translator for the menu (seam S83): our changes, then upstream's own tables. One function per
-- language, so presentation/menu.lua's "translator changed" check stays false from frame to frame.
local locales = {}
local function selectedLanguage(value)
    local online = modules["netfix/online_entry"]
    return labLanguage() or (online and online.language(value)) or M.language(value)
end
function M.locale(menuLocale, language)
    local lang = selectedLanguage(language)
    if locales[lang] then
        return locales[lang]
    end
    local base = menuLocale(false, lang)
    local overrides = (STRINGS.upstream or {})[lang] or {}
    local fn = function(value, ...)
        local own = overrides[value]
        if own then
            if select("#", ...) == 0 then
                return own
            end
            return string.format(own, ...)
        end
        return base(value, ...)
    end
    locales[lang] = fn
    return fn
end

if not (netfix and type(netfix.enabled) == "function" and netfix.enabled("ui")) then
    return M
end

-- Wiring ---------------------------------------------------------------------------------------------

local PHASE = native.net_phases and native.net_phases() or {}
M.PHASES = PHASE
local function idle(phase)
    return phase == PHASE.idle or phase == PHASE.failed or phase == PHASE.closed
end
local function inRoom(phase)
    return phase == PHASE.lobby
        or phase == PHASE.running
        or phase == PHASE.loading
        or phase == PHASE.waiting
        or phase == PHASE.returning
end
local errors = 0
local function guarded(where, fn, ...)
    local ok, a, b = pcall(fn, ...)
    if not ok then
        errors = errors + 1
        if errors <= 5 then
            Isaac.DebugString("LAN_NETWORK NETFIX_UI ERROR " .. where .. " " .. tostring(a))
        end
        return nil
    end
    return a, b
end
local loggedLanguage = false
function M.lang()
    local ok, value = pcall(function()
        return Options and Options.Language
    end)
    value = selectedLanguage(ok and value or nil)
    if value ~= loggedLanguage then
        loggedLanguage = value
        Isaac.DebugString("LAN_NETWORK NETFIX_UI language=" .. tostring(value))
    end
    return M.language(value)
end
local function hidden()
    return roster and roster.hidden() or 0
end
local function rawStatus()
    local fn = rawget(_G, "_IsaacLanStatus")
    local status = type(fn) == "function" and fn() or nil
    return type(status) == "table" and status or {}
end
local function dedicated()
    local module = modules["netfix/dedicated_host"]
    return module and type(module.lobbyState) == "function" and module or nil
end

-- Every join replaces the previous destination. Only a direct join owns an IP address.
-- native.net_join and native.net_steam are wrapped (upstream's
-- _IsaacLanCommand "join" and "steam_*" call them through the native table at each call,
-- tests/netfix/test_netfix_wraps.py). A direct join's attempt has its address; a Steam room's
-- (create, join, accept, rejoin) has none and replaces any earlier direct one, so a Steam failure
-- never reads as a failure of that address (STEAM_PATH 3.3).
-- kept: the failure that ended this guest's last session ({ kind, a, b, key, target, steam }), kept
-- for the menu after the session's own error is gone (upstream clears it once the game leaves the
-- run, STEAM_PATH 8.5); put away by Back (on the LAN or Steam page) or by the next join or session.
local attempt, attempts, dismissed, kept = nil, 0, nil, nil
local STEAM_JOINS = { create = true, join = true, accept = true, rejoin = true }
local function failureKey(status)
    return tostring(status.error) .. "|" .. tostring(attempt and attempt.serial or 0)
end
local function dismiss(status)
    dismissed, kept = failureKey(status), nil
end
if type(native.net_roomcode) == "function" then
    local open = native.net_roomcode
    native.net_roomcode = function(code, privacy, ...)
        attempts = attempts + 1
        attempt = { code = code, privacy = privacy, serial = attempts }
        kept = nil
        local ok = open(code, privacy, ...)
        if not ok then
            return false, T(M.lang(), code == "" and "code_host_1" or "code_fail_1")
        end
        return true
    end
end
if type(native.net_host) == "function" then
    local host = native.net_host
    native.net_host = function(...)
        attempt, kept = nil, nil
        return host(...)
    end
end
if type(native.net_join) == "function" then
    local join = native.net_join
    native.net_join = function(ip, port, ...)
        attempts = attempts + 1
        local target = endpoint and endpoint.format(tostring(ip), port)
            or (tostring(ip) .. ":" .. tostring(port))
        attempt = { target = target, reached = false, serial = attempts }
        kept = nil
        return join(ip, port, ...)
    end
end
if type(native.net_steam) == "function" then
    local steam = native.net_steam
    native.net_steam = function(operation, ...)
        if STEAM_JOINS[operation] then
            attempts = attempts + 1
            attempt = { steam = true, reached = false, serial = attempts }
            kept = nil
        elseif operation == "cancel" then
            dismiss(rawStatus()) -- Back on the Steam page (presentation/menu.lua)
        end
        return steam(operation, ...)
    end
end

-- The last server (our file; switch ui). Loaded once, written only when it changes.
local last, lastLoaded = nil, false
local function lastServer()
    if not lastLoaded then
        lastLoaded = true
        if type(netfix.last_server) == "function" then
            local address, name = netfix.last_server()
            if type(address) == "string" and address ~= "" then
                last = { address = address, name = name or "" }
            end
        end
    end
    return last
end
local function remember(address, name)
    local current = lastServer()
    name = name or ""
    -- A lobby without the name yet (the server sends it on each lobby entry) keeps the one we have.
    if name == "" and current and current.address == address then
        return
    end
    if current and current.address == address and current.name == name then
        return
    end
    if type(netfix.remember_server) == "function" and netfix.remember_server(address, name) then
        last = { address = address, name = name }
        Isaac.DebugString("LAN_NETWORK NETFIX_UI last_server address=" .. address)
    end
end

local lobbyNow = nil -- this frame's dedicated_host lobby state (or nil)
local measured = {} -- [size] = the menu's font (from the last frame's assets)
local function measure(size)
    local font = measured[size]
    return font and function(value)
        return font:GetStringWidthUTF8(value)
    end or nil
end

local function steamSession(status)
    return status.transport == "steam" or (attempt and attempt.steam) == true
end
-- Kinds kept for the menu: what ended a session this guest was in.
local KEPT = {
    lost = true,
    host_left = true,
    host_left_steam = true,
    kicked = true,
    guard = true,
    code_fail = true,
    code_direct_failed = true,
    code_routes_failed = true,
}
-- Every frame (menu and run): a direct join got into the room; a session of ours is live again
-- (the kept failure goes); this guest's session just ended (keep why).
local function noteSession(status)
    local phase = status.phase
    if attempt and not attempt.steam and status.transport ~= "steam" and inRoom(phase) then
        attempt.reached = true
    end
    if phase == PHASE.connecting or inRoom(phase) then
        kept = nil
        return
    end
    if status.hosting == 1 or (phase ~= PHASE.failed and phase ~= PHASE.closed) then
        return
    end
    local key = failureKey(status)
    if key == dismissed or (kept and kept.key == key) then
        return
    end
    local kind, a, b = M.failure(status, nil, attempt)
    if KEPT[kind] then
        kept = {
            kind = kind,
            a = a,
            b = b,
            key = key,
            target = attempt and attempt.target,
            steam = steamSession(status),
        }
        Isaac.DebugString("LAN_NETWORK NETFIX_UI failure_kept kind=" .. kind)
    end
end

-- The failure shown now: the session's own, else the kept one; nil when there is none or the player
-- put it away. Returns { kind, a, b, key, target, steam }.
local function shownFailure(status, networkError)
    local own
    local kind, a, b = M.failure(status, networkError, attempt)
    if kind then
        own = {
            kind = kind,
            a = a,
            b = b,
            key = failureKey(status),
            target = attempt and attempt.target,
            steam = steamSession(status),
        }
    end
    local failure = own or kept
    if not failure or failure.key == dismissed then
        return nil
    end
    return failure
end

-- Every frame the menu draws: note the session (above); remember the server a direct join reached.
local function observe(status)
    local phase = status.phase
    noteSession(status)
    lobbyNow = nil
    local module = dedicated()
    if module then
        lobbyNow = module.lobbyState()
    end
    if
        phase == PHASE.lobby
        and status.hosting ~= 1
        and status.transport == "udp"
        and attempt
        and attempt.target
    then
        remember(attempt.target, lobbyNow and lobbyNow.name or "")
    end
end

-- This frame's failure in the paper of the LAN or Steam page (nil when there is none or the player
-- put it away): kind, a, b, the address joined. A Steam session's failure goes there only in our
-- words (the host left, removed while loading, could not start loading); its other errors stay
-- upstream's line under the rows.
local OWN_STEAM = { host_left_steam = true, kicked = true, guard = true }
local function pageFailure(ui, status, networkError)
    if (ui.page ~= "lan" and ui.page ~= "steam") or not idle(status.phase) or status.recovering then
        return nil
    end
    local failure = shownFailure(status, networkError)
    if not failure then
        return nil
    end
    if (failure.steam or ui.page == "steam") and not OWN_STEAM[failure.kind] then
        return nil
    end
    return failure.kind, failure.a, failure.b, failure.target
end
M.pageFailure = pageFailure

local function returnToCode(ui, status, edit)
    dismiss(status)
    ui.page, ui.selection, ui.errorText = "modes", 1, ""
    modules["netfix/online_entry"].returnToCode(attempt.code, edit)
end

local function routeLabels(stats, lang, status)
    local paths = pathKinds(stats, status)
    local groups = {}
    for _, kind in ipairs({ "probe", "direct", "relay" }) do
        local labels = {}
        for id = 1, native.max_players do
            if paths[id] == kind then
                labels[#labels + 1] = "P" .. id
            end
        end
        if #labels > 0 then
            groups[#groups + 1] = T(
                lang,
                kind == "probe" and "code_probing" or "code_" .. kind,
                table.concat(labels, " ")
            )
        end
    end
    return table.concat(groups, "  ")
end

local function roomInvite(ui, lang)
    local now = Isaac.GetTime()
    local invite = ui.invite
    if not invite or invite.session ~= attempt then
        invite = { session = attempt, refresh = now }
        ui.invite = invite
    end
    if now >= invite.refresh then
        local code, stats = native.net_roomcode_info()
        invite.code = #code == 13 and code:match("^[A-Z2-7]+$") or nil
        invite.stats = stats
        invite.refresh = now + 500
    end
    return invite
end

function M.copyCodeRow(row, ui)
    local lang = M.lang()
    local invite = roomInvite(ui, lang)
    local feedback = invite.untilMs and Isaac.GetTime() < invite.untilMs
    row(T(lang, feedback and invite.result or "code_copy"), function()
        local ok = native.menu_copy_roomcode(invite.code)
        invite.result = ok and "code_copied" or "code_copy_fail"
        invite.untilMs = Isaac.GetTime() + 1800
    end, invite.code ~= nil)
end

-- Seam S82 (presentation/menu_model.lua rows): rows we own. Returns true when it added them.
-- row, command and translate are menu_model's own helpers (its row builder, its guarded command
-- and its translator).
function M.rows(row, ui, status, deps, command, translate)
    local lang = M.lang()
    local phase = status.phase or PHASE.idle
    if ui.page == "netfixLeave" then
        if phase ~= PHASE.lobby then
            ui.page, ui.selection = "lan", 1
            return false
        end
        row(T(lang, "stay"), function()
            ui.page, ui.selection = "lan", 1
        end)
        row(T(lang, status.hosting == 1 and "disband" or "leave_room"), function()
            ui.page, ui.selection = "lan", 1
            if command("close") then
                if status.transport == "steam" then
                    ui.page = "steam"
                elseif status.transport == "roomcode" and attempt then
                    returnToCode(ui, status, false)
                end
            end
        end)
        return true
    end
    if ui.page == "modes" then
        local free = idle(phase) and not status.recovering
        local record = free and lastServer() or nil
        if record then
            -- The row's own font (presentation/menu.lua draws a row at 12 unless it is wider than
            -- 138, then shrinks it): cut the name instead, so the row keeps its size.
            row(M.fit(M.continueLabel(lang, record), 138, measure(12)), function()
                local host, port
                if endpoint then
                    host, port = endpoint.parse(record.address)
                end
                if host then
                    ui.ip, ui.port = host, tostring(port)
                end
                ui.page, ui.selection = "lan", 1
                command("join", record.address)
            end)
        end
        row(T(lang, "lan_row"), function()
            ui.page, ui.selection = "lan", 1
        end)
        -- Both of these leave a room without asking (UI survey U02): not offered in one (P5).
        if status.steamAvailable and free then
            row(translate("Steam 联机"), function()
                if command("close") then
                    ui.page, ui.selection = "steam", 1
                end
            end)
        end
        -- Official Online Play is not offered while one of our joins is under way either: a Steam
        -- operation, a Steam invite being handled, a connection (STEAM_PATH 9.2: a late request of
        -- it switched the joined guest's input off).
        if deps.native.menu_official and free and not M.joining(status) then
            row(translate("官方联机"), function()
                if command("close") then
                    deps.native.menu_official()
                    deps.hide()
                end
            end)
        end
        row(translate("返回"), function()
            deps.hide()
        end)
        return true
    end
    if phase == PHASE.connecting and status.transport ~= "steam" and not status.prepared then
        row(T(lang, "cancel"), function()
            if command("close") and attempt and attempt.code ~= nil then
                returnToCode(ui, status, false)
            end
        end)
        return true
    end
    local failure = ui.page == "lan"
        and idle(phase)
        and not status.recovering
        and status.transport ~= "steam"
        and shownFailure(status)
    if failure and attempt and attempt.code ~= nil then
        local host = attempt.code == ""
        row(T(lang, host and "code_recreate" or "code_retry"), function()
            if host then
                command("room_create", "direct")
            else
                command("room_join", attempt.privacy .. ":" .. attempt.code)
            end
        end)
        if not host then
            row(T(lang, "code_edit"), function()
                returnToCode(ui, status, true)
            end)
        end
        row(T(lang, "back"), function()
            returnToCode(ui, status, false)
        end)
        return true
    end
    if
        failure
        and not failure.steam
        and failure.target
        and (failure.kind == "lost" or failure.kind == "host_left")
    then
        local key, target = failure.key, failure.target
        row(T(lang, "reconnect"), function()
            command("join", target)
        end)
        row(T(lang, "leave"), function()
            dismissed, kept = key, nil
            ui.selection = 1
        end)
        return true
    end
    return false
end

-- Seam S84 (presentation/menu.lua, Escape): Back in the lobby asks first; Back from the LAN page goes
-- to the online page with its LAN row selected and puts a failure away. True when handled.
function M.back(ui, status)
    local phase = status.phase or PHASE.idle
    if ui.page == "netfixLeave" then
        ui.page, ui.selection = "lan", 1
        return true
    end
    if ui.page == "lan" and phase == PHASE.lobby and not status.recovering then
        ui.page, ui.selection = "netfixLeave", 1
        return true
    end
    if
        ui.page == "lan"
        and phase == PHASE.connecting
        and status.transport ~= "steam"
        and not status.prepared
    then
        _IsaacLanCommand("close")
        if attempt and attempt.code ~= nil then
            returnToCode(ui, status, false)
        end
        return true
    end
    if
        ui.page == "lan"
        and idle(phase)
        and not status.recovering
        and attempt
        and attempt.code ~= nil
    then
        returnToCode(ui, status, false)
        return true
    end
    if ui.page == "lan" and idle(phase) and not status.recovering then
        kept = nil -- Back puts the last session's failure away, wherever Back then goes
    end
    if
        ui.page == "lan"
        and idle(phase)
        and not status.recovering
        and (native.menu_official or status.steamAvailable)
    then
        dismiss(status)
        ui.page = "modes"
        ui.selection = lastServer() and 2 or 1 -- the LAN row, under Continue when it is there
        return true
    end
    return false
end

-- A title for a width: drawn smaller (down to TITLE_MIN_SCALE) rather than cut; only what does not
-- fit even then is cut with "…". Returns the text and the width to draw it in (menu.lua's centered
-- scales a text wider than that width down to it).
local TITLE_WIDTH, TITLE_MIN_SCALE = 146, 0.8
function M.fitTitle(value, width, measure)
    width = width or TITLE_WIDTH
    return M.fit(value, width / TITLE_MIN_SCALE, measure), width
end

-- Seam S86: the paper's title in the lobby, and the width it is drawn in (nil: upstream's drawing).
function M.heading(heading, ui, status, font)
    if ui.page == "lan" and status.phase ~= PHASE.lobby and attempt and attempt.code ~= nil then
        return T(M.lang(), "code_title")
    end
    if status.phase ~= PHASE.lobby or (ui.page ~= "lan" and ui.page ~= "netfixLeave") then
        return heading
    end
    measured[16] = font or measured[16]
    local title = M.roomTitle(M.lang(), hidden(), lobbyNow and lobbyNow.name)
    return M.fitTitle(title, TITLE_WIDTH, measure(16))
end

-- Seam S87: where the rows start and their gap, leaving room for a failure's lines or the strip.
local plan = {}
function M.layout(ui, status, rows, yStart, gap, networkError, assets, translate)
    plan = {}
    if type(assets) == "table" then
        measured[10], measured[12], measured[16] = assets[10], assets[12], assets[16]
    end
    guarded("observe", observe, rawStatus())
    local lang = M.lang()
    local small = measure(10)
    local kind, a, b, target = pageFailure(ui, status, networkError)
    local lines
    if kind then
        lines = M.failureLines(lang, kind, a, b, target, translate)
    elseif ui.page == "lan" and idle(status.phase) and (ui.errorText or "") ~= "" then
        lines = { translate and translate(ui.errorText) or ui.errorText }
    end
    if lines and #lines > 0 and small then
        local wrapped = M.noteLines(lines, function(value)
            return small(value) * NOTE_SCALE
        end)
        local start, step, inside = M.noteLayout(#wrapped, #rows, yStart, gap)
        if not inside then
            -- Its own strip under the paper: room for the small font at its own size.
            wrapped = M.noteLines(lines, small, NOTE_STRIP_TEXT)
        end
        plan.lines, plan.y, plan.inside = wrapped, TOP_LINES_Y, inside
        yStart, gap = start, step
    elseif status.phase == PHASE.lobby and ui.page == "lan" and lobbyNow then
        local raw = rawStatus()
        plan.strip = M.countdownText(lang, lobbyNow.state, lobbyNow.seconds, raw, hidden())
        if plan.strip then
            yStart = yStart + STRIP_ROWS
            if #rows >= 5 then
                gap = math.min(gap, 20)
            end
        end
    end
    if status.phase == PHASE.lobby and ui.page == "lan" and #rows > 1 then
        gap = math.min(gap, math.floor((PAPER_BOTTOM - yStart) / (#rows - 1)))
    end
    plan.yStart, plan.gap = yStart, gap
    return yStart, gap
end

-- Seam S88: the name line of a seat card (DESIGN_UI 4.4) and its ping. Returns true when it drew
-- the name line (upstream's line is then skipped).
local AMBER, RED, INK, SOFT, GREEN
local function colors()
    if not AMBER then
        GREEN = KColor(0.10, 0.36, 0.12, 1) -- "Ready to start": an accent apart from the amber reasons
        AMBER = KColor(0.45, 0.27, 0.06, 1)
        RED = KColor(0.44, 0.06, 0.06, 1)
        INK = KColor(0.18, 0.14, 0.14, 1)
        SOFT = KColor(0.18, 0.14, 0.14, 0.72)
    end
end
function M.compactSeat(seat, localSlot, status, name)
    local lang = M.lang()
    local player = "P" .. (seat + 1)
    if seat == localSlot then
        player = T(lang, "you", player)
    end
    local ping = status["ping" .. seat]
    return player .. "  " .. name, M.pingShown(ping, false) and T(lang, "ping", ping) or nil
end

function M.card(centered, text, seat, localSlot, status, x, y, marks, name)
    colors()
    local portraitX = x + (marks and 34 or 63) -- presentation/menu.lua's card layout
    local lang = M.lang()
    local mine = seat == localSlot
    local ping = status["ping" .. seat]
    if math.type(ping) == "integer" and ping > PING_SHOWN_MS then
        -- The card's lower right: on the name line, right-aligned (the status line under it is
        -- centred across the card and leaves no room); under the status line when the name
        -- reaches that far.
        local value = T(lang, "ping", ping)
        local small = measure(10)
        local width = small and small(value) or 30
        local nameRight = portraitX
        if name and small then
            nameRight = portraitX + math.min(small(name), marks and 60 or 110) / 2
        end
        if nameRight + 6 <= x + 121 - width then
            text(value, x + 121 - width, y + 66, 10, AMBER)
        else
            text(value, x + 121 - width, y + 88, 10, AMBER)
        end
    end
    if not mine then
        return false
    end
    -- The name stays where every other card has it (centred under the portrait, the same width);
    -- the card is marked as ours by the amber name and a "You" tag left of the card's P tab.
    if name then
        centered(name, portraitX, y + 66, 10, AMBER, marks and 60 or 110)
    end
    local tag = T(lang, "you_tag")
    local small = measure(10)
    local width = small and small(tag) or 12
    text(tag, x + CARD_TAG_RIGHT - width, y + CARD_TAG_Y, 10, AMBER)
    return true
end

-- Seam S89: upstream's message lines, drawn by draw() inside the paper instead of under it.
local messages = nil
function M.messages(errorText, lines, color, listPage)
    messages = { text = errorText, lines = lines, color = color, listPage = listPage }
end

-- A small paper strip (the pause banner's art, onlinelobby.anm2 layer 39 on Repentance+; the seed
-- note on Repentance) centred at (cx, cy) on the canvas, `width` wide.
local strip, stripNative
local STRIP_ART_WIDTH = 170 -- layer 39 at scale 1 (pause banner)
local STRIP_ART_X, STRIP_ART_Y = 106, 232 -- centre of layer 39 from its render position, scale 1
local STRIP_ART_HEIGHT = 40 -- layer 39's height at scale 1
local STRIP_CAP = 18 -- each torn end of layer 39 (art pixels), kept unstretched
local STRIP_HEIGHT = 13 -- a one-line strip
local function stripSprite()
    if not strip then
        local resources = native.presentation_assets or {}
        stripNative = resources.native_lobby
        strip = Sprite()
        if stripNative then
            strip:Load("gfx/ui/main menu/onlinelobby.anm2", true)
            strip:SetFrame("Background", 0)
        else
            strip:Load("gfx/ui/main menu/seedunlockpaper.anm2", true)
            strip:SetFrame("Idle", 0)
        end
    end
    return strip
end
-- A piece of paper `width` x `height` centred at (cx, cy) on the canvas: the pause banner's art
-- (onlinelobby.anm2 layer 39 on Repentance+), its two torn ends kept at their own proportions and
-- only the middle stretched (three slices cut with the render clamps); the seed note on Repentance.
local function drawPaper(origin, cx, cy, width, height)
    local art = stripSprite()
    if not stripNative then
        art.Scale = Vector(0.70 * width / STRIP_ART_WIDTH, 0.22 * height / STRIP_HEIGHT)
        art:RenderLayer(0, origin + Vector(cx, cy))
        return
    end
    local s = height / STRIP_ART_HEIGHT
    local cap = STRIP_CAP * s
    local middle = math.max(0, width - 2 * cap)
    local inner = STRIP_ART_WIDTH - 2 * STRIP_CAP
    local left = cx - width / 2
    -- The art's left edge sits STRIP_ART_X - STRIP_ART_WIDTH / 2 right of the render position.
    local edge = STRIP_ART_X - STRIP_ART_WIDTH / 2
    local y = cy - STRIP_ART_Y * s
    art.Scale = Vector(s, s)
    art:RenderLayer(
        39,
        origin + Vector(left - edge * s, y),
        Vector.Zero,
        Vector(STRIP_ART_WIDTH - STRIP_CAP, 0)
    )
    art:RenderLayer(
        39,
        origin + Vector(left + width - (edge + STRIP_ART_WIDTH) * s, y),
        Vector(STRIP_ART_WIDTH - STRIP_CAP, 0),
        Vector.Zero
    )
    if middle > 0 then
        local sx = middle / inner
        art.Scale = Vector(sx, s)
        art:RenderLayer(
            39,
            origin + Vector(left + cap - (edge + STRIP_CAP) * sx, y),
            Vector(STRIP_CAP, 0),
            Vector(STRIP_CAP, 0)
        )
    end
    art.Scale = Vector(1, 1)
end
local function drawStrip(origin, cx, cy, width)
    drawPaper(origin, cx, cy, width, STRIP_HEIGHT)
end
local function stripText(text, origin, value, cx, cy, color, widest)
    local small = measure(10)
    local width = small and small(value) or 120
    widest = widest or (CANVAS_W - 20)
    drawStrip(origin, cx, cy, math.min(widest, math.max(90, width + 24)))
    if width > widest - 16 then
        text(value, cx - (widest - 16) / 2, cy - 6, 10, color, widest - 16)
        return
    end
    text(value, cx - width / 2, cy - 6, 10, color)
end

local function versionLine(text, lang)
    local number = M.versionNumber(netfix.version)
    if not number then
        return
    end
    local name = lang == "zh" and netfix.product_name_zh or netfix.product_name
    local value = T(lang, "version_line", tostring(name or ""), number)
    local small = measure(10)
    local width = small and small(value) or 0
    text(value, CANVAS_W - 6 - width, CANVAS_H - 14, 10, SOFT)
end

-- Seam S39 (end of presentation/menu.lua's menu render): everything else we draw on the menu, with
-- the menu's own helpers and state (text, translator, ui table, rows, assets, canvas origin,
-- centred text, local addresses, selected challenge, online page or not).
function M.draw(text, message, ui, rows, assets, origin, centered, addresses, challenge, modes)
    local ctx = {
        rows = rows,
        origin = origin,
        centered = centered,
        addresses = addresses,
        challenge = challenge,
        modes = modes,
        listPage = messages and messages.listPage,
    }
    colors()
    local lang = M.lang()
    local status = rawStatus()
    assets = assets or {}
    measured[10], measured[12], measured[16] = assets[10], assets[12], assets[16]
    local small = measure(10)
    local phase = status.phase
    local shift = ctx.modes and 128 or 0
    local cx = PAPER_CENTER + shift
    versionLine(text, lang)
    -- Connecting (4.3): where to, over the Cancel row.
    if phase == PHASE.connecting and status.transport ~= "steam" and not status.prepared then
        local joining = attempt
                and attempt.code ~= nil
                and T(lang, attempt.code == "" and "code_open" or "code_join")
            or T(lang, "connecting", attempt and attempt.target or ui.ip or "")
        local normal = measure(12)
        local lines = normal and M.wrap(joining, PAPER_TEXT, normal) or { joining }
        for index, line in ipairs(lines) do
            ctx.centered(line, cx, 96 + (index - 1) * 14, 12, INK)
        end
    end
    if status.recovering then
        -- Upstream offers Reconnect / Leave; say what happened (a guest that could not start
        -- loading is put into recovery by net_fail, runtime/session.cpp bridgeFailure).
        ctx.centered(M.recoveringLine(lang, status, attempt), cx, TOP_LINES_Y, 10, RED, PAPER_TEXT)
    end
    -- Failures and upstream's messages: inside the paper.
    if plan.lines then
        local font = measured[10]
        local scale = plan.inside and NOTE_SCALE or 1
        local function note(line, y, x)
            local color = line.first and RED or INK
            x = x or cx
            if not font then
                ctx.centered(line.text, x, y, 10, color)
                return
            end
            local width = font:GetStringWidthUTF8(line.text) * scale
            font:DrawStringScaledUTF8(
                line.text,
                math.floor(ctx.origin.X + x - width / 2),
                math.floor(ctx.origin.Y + y),
                scale,
                scale,
                color,
                0,
                false
            )
        end
        if plan.inside then
            for index, line in ipairs(plan.lines) do
                note(line, plan.y + (index - 1) * NOTE_LINE)
            end
        else
            -- The paper has no room: a strip of the same paper under it, clear of its edge.
            local widest = 0
            for _, line in ipairs(plan.lines) do
                widest = math.max(widest, font and font:GetStringWidthUTF8(line.text) or 150)
            end
            local height = #plan.lines * NOTE_LINE + 6
            local top = NOTE_STRIP_Y - height / 2
            local width = math.min(NOTE_STRIP_TEXT + 20, widest + 24)
            -- Under the paper, but inside the canvas (it is the whole screen at 480 x 270).
            local stripX = math.max(cx, width / 2 + 4)
            drawPaper(ctx.origin, stripX, NOTE_STRIP_Y, width, height)
            for index, line in ipairs(plan.lines) do
                note(line, top + 3 + (index - 1) * NOTE_LINE, stripX)
            end
        end
    elseif messages and small then
        local lines = {}
        if messages.lines then
            for _, line in ipairs(messages.lines) do
                lines[#lines + 1] = line
            end
        elseif (messages.text or "") ~= "" then
            local text = messages.text
            -- The session's own failure (network error) off the LAN page: put away with Back, else
            -- in our words, never upstream's raw English.
            local failed = status.error ~= "" and (text == status.error or text == ctx.networkError)
            local kind, a, b
            if failed then
                if dismissed ~= failureKey(status) then
                    kind, a, b = M.failure(status, ctx.networkError, attempt)
                end
                text = nil
            end
            local parts = kind
                    and M.failureLines(lang, kind, a, b, attempt and attempt.target, message)
                or (text and { message(text) })
                or {}
            for _, part in ipairs(parts) do
                for _, line in ipairs(M.wrap(part, PAPER_TEXT, small)) do
                    lines[#lines + 1] = line
                end
            end
        end
        if #lines > 0 then
            local rows = ctx.rows or {}
            local y = ctx.listPage and 238 or ((plan.yStart or 89) + #rows * (plan.gap or 23) + 4)
            if not ctx.listPage and y + #lines * LINE > PAPER_BOTTOM + LINE then
                y = 238
            end
            local footer = status.transport == "roomcode" and phase == PHASE.lobby and y >= 225
            for index, line in ipairs(lines) do
                ctx.centered(
                    line,
                    footer and 324 or cx,
                    (footer and 224 or y) + (index - 1) * LINE,
                    10,
                    messages.color or RED,
                    footer and 244 or 430
                )
            end
        end
    end
    messages = nil
    if phase == PHASE.lobby and status.transport == "roomcode" then
        local invite = roomInvite(ui, lang)
        invite.paths = routeLabels(invite.stats, lang, status)
        text(T(lang, "code_label", invite.code or "…"), 25, 237, 10, INK, 300)
        text(invite.paths, 25, 250, 10, INK, 300)
    else
        ui.invite = nil
    end
    if phase == PHASE.lobby and status.transport == "udp" then
        local footer = M.footer(
            lang,
            status.hosting == 1,
            ctx.addresses,
            status.port,
            attempt and attempt.target
                or (ui.ip ~= "" and endpoint and endpoint.format(ui.ip, ui.port))
        )
        if footer then
            text(M.fit(footer, 300, small), 25, 250, 10, INK) -- clear of the version line
        end
    end
    if phase == PHASE.lobby and ui.page == "lan" then
        if plan.strip then
            stripText(text, ctx.origin, plan.strip, PAPER_CENTER, STRIP_Y, AMBER, STRIP_WIDTH)
        end
        -- Why Start Game is grey, or that it can be used now (the host's own lobby).
        if status.hosting == 1 and small then
            local start = message("开始游戏")
            for index, item in ipairs(ctx.rows or {}) do
                if item.label == start then
                    local required = ctx.challenge and ctx.challenge.requiredPlayers or 0
                    local reason, short, ready =
                        M.startNote(lang, item.enabled, status, hidden(), required)
                    if reason then
                        local normal = measure(12)
                        local x = 49 + (normal and normal(item.label) or 48) + 8
                        local y = (plan.yStart or 89) + (index - 1) * (plan.gap or 23) + 2
                        if short and small(reason) > 190 - x then
                            reason = short
                        end
                        text(M.fit(reason, 190 - x, small), x, y, 10, ready and GREEN or AMBER)
                    end
                end
            end
        end
    end
end

-- In a run (DESIGN_UI 4.5) ---------------------------------------------------------------------------
-- Drawn from the menu's render while the menu is not shown (seam S85: after upstream's latency
-- labels, vote ring and banner, above the HUD), from the vote ring (S91, S92), the chat (S77, S93),
-- the pause banner (S73) and right after the native minimap (S90).

local VOTE_LIFT = 10 -- the ring moves up to leave a line under it for who has not voted
local HUD_OFFSET_Y = 12 -- the HUD offset setting moves bottom elements up by up to this much
local LABEL_SCALE = 1 -- a panel's number and latency: the small font at its own size, crisp
-- From a panel's anchor to its label: over the first heart (the hearts start 6 left of the anchor),
-- one line above them (upstream's 0.6-sized latency label sat at 12, -13).
local PANEL_DX, PANEL_DY = -5, 19
-- Canvas rows of the run's strips: under the pause banner (24) and the top HUD panels, clear of
-- them at 480 x 270 where the canvas is the whole screen; at the bottom (the death screen's strip).
local GHOST_STRIP_Y, BOTTOM_STRIP_Y = 46, 248
local PAUSE_SETTLE_MS = 400 -- the native pause menu slides in; draw on it after this
-- The native pause menu's paper (Repentance+). It is neither centred nor anchored to an edge:
-- measured in the lab at two screen sizes (640 x 360: left 286, top 266; 480 x 270, the size most
-- 16:9 screens get: left 174, top 178.5; 154 wide both times), its top left is
-- (0.7 W - 162, 0.9722 H - 84). The Resume row's text sits 16..144 right of the paper's left edge
-- and 4..21 under its top.
function M.pausePaper(width, height)
    return 0.7 * width - 162, 0.9722 * height - 84
end
local PAUSE_PAPER_WIDTH = 154
local RESUME_ROW = { x = 14, y = 3, width = 132, height = 20 }
local PAPER_RGB = { 199 / 255, 178 / 255, 154 / 255 } -- the pause menu paper (flat in the frames)

local ORANGE, SHADOW, MUTED
local function runColors()
    if not ORANGE then
        ORANGE = KColor(1, 0.62, 0.22, 1)
        SHADOW = KColor(0.06, 0.04, 0.03, 0.85)
        MUTED = KColor(0.86, 0.82, 0.74, 1)
    end
end
local function hudOffset()
    local ok, value = pcall(function()
        return Options and Options.HUDOffset
    end)
    return (ok and type(value) == "number") and math.max(0, math.min(1, value)) or 0
end
local function clock()
    return Isaac.GetTime()
end
local function shadowed(font, value, x, y, scale, color, alpha)
    x, y = math.floor(x), math.floor(y)
    local a = alpha or 1
    font:DrawStringScaledUTF8(
        value,
        x + 1,
        y + 1,
        scale,
        scale,
        KColor(SHADOW.Red, SHADOW.Green, SHADOW.Blue, SHADOW.Alpha * a),
        0,
        false
    )
    font:DrawStringScaledUTF8(
        value,
        x,
        y,
        scale,
        scale,
        KColor(color.Red, color.Green, color.Blue, color.Alpha * a),
        0,
        false
    )
end
local fill
local function rect(x, y, width, height, rgb, alpha)
    if not fill then
        fill = Sprite()
        fill:Load("gfx/ui/bossoverlay_whiteout.anm2", true)
        fill:SetFrame("Fade", 15)
    end
    -- As upstream's rects (presentation/vote_progress.lua): the whiteout frame adds white.
    fill.Scale = Vector(width / 480, height / 270)
    fill.Color = Color(0, 0, 0, alpha, rgb[1] - 1, rgb[2] - 1, rgb[3] - 1)
    fill:Render(Vector(x, y))
end

local function localPlayer(status)
    local ok, heads = pcall(native.rooms_heads)
    local index = ok and type(heads) == "table" and heads[tostring(status.slot or 0)]
    return index and Isaac.GetPlayer(index) or nil, ok and heads or nil
end
local function mapHeld(player)
    return player ~= nil and Input.IsActionPressed(ButtonAction.ACTION_MAP, player.ControllerIndex)
end
local function down(player)
    return player ~= nil and (player:IsDead() or player:IsCoopGhost())
end
-- Some other shown, connected seat's player is up (the local player waits for the next floor).
local function teammateUp(status, mask)
    local ok, heads = pcall(native.rooms_heads)
    if not ok or type(heads) ~= "table" then
        return false
    end
    for key, index in pairs(heads) do
        local seat = math.tointeger(tonumber(key))
        if
            seat
            and seat ~= status.slot
            and (not roster or roster.shown(seat, mask))
            and ((status.connected or 0) >> seat) & 1 == 1
        then
            local player = Isaac.GetPlayer(index)
            if player and not down(player) then
                return true
            end
        end
    end
    return false
end

-- The local view's floor and room: a change restarts the panels' numbers; so does the end of a
-- floor wait (the new floor only shows then).
local run = { room = nil, since = nil, paused = nil, waited = nil, floor = {} }
local function track(status, now)
    local positions = status.positions or native.rooms_positions()
    local at = positions[tostring(status.slot or 0)]
    local level = Game():GetLevel()
    local stage = level:GetStage() * 16 + level:GetStageType()
    local ended
    run.waited, ended = M.floorStep(run.floor, status.runId, stage, status.tick, now)
    local key = at and (stage .. ":" .. tostring(at.index) .. ":" .. tostring(at.dimension)) or nil
    if (key and key ~= run.room) or ended then
        run.room, run.since = key or run.room, now
    end
    if (status.pause or 0) > 0 then
        run.paused = run.paused or now
    else
        run.paused = nil
    end
    return positions
end

-- A map hold is observed, not consumed. Chat still owns completion and the
-- game's native minimap still owns its press, release and zoom transitions.
local partySheet, partyHead
local SIGNAL = {
    [0] = { 0.42, 0.37, 0.32 },
    { 0.60, 0.14, 0.12 },
    { 0.66, 0.32, 0.08 },
    { 0.34, 0.45, 0.12 },
    { 0.12, 0.41, 0.18 },
}
local function playerInk(number)
    local rgb = M.playerColor(number)
    return KColor(rgb[1] / 255, rgb[2] / 255, rgb[3] / 255, 1)
end

local function drawParty(font, status, bounds, rows)
    if not partySheet then
        partySheet = Sprite()
        partySheet:Load("gfx/ui/main menu/seedunlockpaper.anm2", true)
        partySheet:SetFrame("Idle", 0)
        partyHead = Sprite()
        partyHead:Load("gfx/ui/coop menu.anm2", true)
        partyHead.Scale = Vector(0.45, 0.45)
    end
    local x = bounds.x
    -- The paper frame includes transparent margins and an off-centre pivot.
    -- Fit its printable area, not the full texture, to the ten-row bounds.
    partySheet.Scale = Vector(bounds.width / 236, bounds.height / 104)
    partySheet:Render(Vector(x + bounds.width / 2, bounds.y + bounds.height * 0.55))
    for index, row in ipairs(rows) do
        local y = bounds.y + LIST_INSET + (index - 1) * ROW_HEIGHT
        local bars = M.wanBars(status["network" .. row.seat])
        for i = 1, 4 do
            local high = i * 2 + 1
            local live = i <= bars
            rect(
                x + 11 + 3 * i,
                y + 12 - high,
                2,
                high,
                SIGNAL[live and bars or 0],
                live and 1 or bars == 0 and 0.85 or 0.35
            )
        end
        partyHead:SetFrame("Main", row.head)
        partyHead:RenderLayer(0, Vector(x + 37, y + 11))
        shadowed(font, "P" .. row.number, x + 48, y + 2, 1, playerInk(row.number))
        font:DrawStringUTF8(
            row.name,
            x + 71,
            y + 2,
            row.seat == status.slot and GREEN or INK,
            0,
            false
        )
    end
end

local function partyList(font, status, mask, held, now, maps, character)
    if not held then
        run.heldSince = nil
        return
    end
    run.heldSince = run.heldSince or now
    if now - run.heldSince < HOLD_MS then
        return
    end
    local members = status.connected & ~mask
    local cache = run.list
    if
        not cache
        or cache.runId ~= status.runId
        or cache.members ~= members
        or now >= cache.refresh
    then
        local paths
        if status.transport == "roomcode" then
            local _, stats = native.net_roomcode_info()
            paths = pathKinds(stats, status)
        end
        cache = {
            runId = status.runId,
            members = members,
            refresh = now + NAME_REFRESH_MS,
            rows = M.partyRows(
                status,
                mask,
                character,
                native.menu_player_name,
                measure(10),
                paths,
                M.lang()
            ),
        }
        run.list = cache
    end
    local bounds = M.partyBounds(Isaac.GetScreenWidth(), Isaac.GetScreenHeight(), #cache.rows, maps)
    if bounds then
        drawParty(font, status, bounds, cache.rows)
    end
    return bounds
end

-- Use the same head ownership, local room and mirror transform as chat
-- bubbles. The temporary local-view scope must not retain player objects.
local function overhead(font, status, mask, heads, positions, maps, sheet)
    local here = positions[tostring(status.slot)]
    if not here or not heads then
        return
    end
    local actors = {}
    for seat = 0, status.players - 1 do
        local key = tostring(seat)
        local at, index = positions[key], heads[key]
        if
            index
            and at
            and at.index == here.index
            and at.dimension == here.dimension
            and (status.connected & (1 << seat)) ~= 0
            and roster.shown(seat, mask)
        then
            local player = Isaac.GetPlayer(index)
            if player and player.Visible then
                actors[#actors + 1] = { number = roster.number(seat, mask), player = player }
            end
        end
    end
    if #actors == 0 then
        return
    end
    local width, height = Isaac.GetScreenWidth(), Isaac.GetScreenHeight()
    local occupied = {}
    for _, map in pairs(maps) do
        if map.alpha > 0 then
            occupied[#occupied + 1] = {
                x = map.left,
                y = map.top,
                width = map.right - map.left,
                height = map.bottom - map.top,
            }
        end
    end
    if sheet then
        occupied[#occupied + 1] = sheet
    end
    native.api_with_local_view(function()
        local mirror = Game():GetRoom():IsMirrorWorld()
        for _, actor in ipairs(actors) do
            local point = Isaac.WorldToScreen(actor.player.Position)
            local cx = mirror and width - point.X or point.X
            local cy = point.Y - 14 - 30 * actor.player.SpriteScale.Y
            if cx >= 0 and cx <= width and point.Y >= 0 and point.Y <= height then
                local value = "P" .. actor.number
                local scale = 0.85
                local w = font:GetStringWidthUTF8(value) * scale
                local x, y = modules["presentation/chat_layout"].avoidOverlap(
                    cx - w / 2,
                    cy,
                    w,
                    10,
                    width,
                    height,
                    occupied
                )
                shadowed(font, value, x, y, scale, playerInk(actor.number))
            end
        end
    end)
end

local function panelLabels(font, lang, status, mask, held, now)
    local huds = native.presentation_player_huds and native.presentation_player_huds() or {}
    local width = Isaac.GetScreenWidth()
    for _, entry in
        ipairs(M.panelLabels(lang, status, huds, mask, held, run.since and now - run.since))
    do
        local x = entry.x + PANEL_DX
        local y = math.max(1, entry.y - PANEL_DY)
        local numberWidth = entry.label and font:GetStringWidthUTF8(entry.label) * LABEL_SCALE or 0
        local pingWidth = entry.ping and font:GetStringWidthUTF8(entry.ping) * LABEL_SCALE or 0
        local total = numberWidth + pingWidth + ((entry.label and entry.ping) and 4 or 0)
        x = math.max(1, math.min(width - total - 1, x))
        if entry.label then
            shadowed(font, entry.label, x, y, LABEL_SCALE, playerInk(entry.number), entry.alpha)
            x = x + numberWidth + 4
        end
        if entry.ping then
            shadowed(font, entry.ping, x, y, LABEL_SCALE, ORANGE)
        end
    end
end

-- A player who did not pause: the native pause menu's Resume row is greyed and a strip above the
-- menu says who can resume (upstream: only the one who paused can, runtime/session.cpp controls).
local function pauseNote(text, origin, value, now)
    if not run.paused or now - run.paused < PAUSE_SETTLE_MS then
        return
    end
    local ok, menu = pcall(native.pause_menu_state)
    if not ok or type(menu) ~= "table" or menu.page ~= 1 then -- 1: the root page (menu_state.h)
        return
    end
    -- A mode drawing the menu itself: its paper is `lift` higher; on its
    -- own page there is no Resume row to grey.
    local mode = rawget(_G, "_NetfixModePresentation")
    local drawn, lift = nil, 0
    if type(mode) == "table" and type(mode.pauseDrawn) == "function" then
        local okDrawn, shown, up = pcall(mode.pauseDrawn)
        drawn, lift = okDrawn and shown or nil, okDrawn and tonumber(up) or 0
    end
    if drawn == "page" then
        return
    end
    local left, top = M.pausePaper(Isaac.GetScreenWidth(), Isaac.GetScreenHeight())
    top = top - lift
    rect(
        left + RESUME_ROW.x,
        top + RESUME_ROW.y,
        RESUME_ROW.width,
        RESUME_ROW.height,
        PAPER_RGB,
        0.62
    )
    -- Right above the paper, centred on it.
    local x, y = left + PAUSE_PAPER_WIDTH / 2, top - 9
    stripText(text, origin, value, x - origin.X, y - origin.Y, INK)
end

-- The active mode's strip for a seat that is down (downText), or nil.
local function modeDown(lang)
    local mode = rawget(_G, "_NetfixModePresentation")
    if type(mode) ~= "table" or type(mode.downText) ~= "function" then
        return nil
    end
    local ok, text = pcall(mode.downText, lang)
    return ok and type(text) == "string" and text or nil
end

local function inRun(text, origin, status, character)
    if status.phase ~= PHASE.running or not status.prepared then
        run.heldSince, run.list = nil, nil
        return
    end
    runColors()
    local font = measured[10]
    if not font then
        return
    end
    local now = clock()
    local lang = M.lang()
    local mask = hidden()
    local player, heads = localPlayer(status)
    local held = guarded("map", mapHeld, player) == true
    local positions = track(status, now)
    if run.waited then
        run.heldSince = nil
        local floor = M.floorText(lang, run.waited)
        if floor then
            stripText(text, origin, floor, CANVAS_W / 2, BOTTOM_STRIP_Y, INK)
        end
        return floor ~= nil
    end
    panelLabels(font, lang, status, mask, held, now)
    local members = status.connected & ~mask
    if members & (members - 1) ~= 0 and (status.pause or 0) == 0 and not Game():IsPaused() then
        local maps = native.presentation_minimap()
        local show = (held or Input.IsButtonPressed(Keyboard.KEY_TAB, 0))
            and not _IsaacLanChatBusy()
        local sheet =
            guarded("party-list", partyList, font, status, mask, show, now, maps, character)
        guarded("player-labels", overhead, font, status, mask, heads, positions, maps, sheet)
    else
        run.heldSince = nil
    end
    local wait = M.pauseWait(lang, status, mask)
    if wait then
        pauseNote(text, origin, wait, now)
    end
    local isDown = down(player)
    local ghost =
        M.ghostText(lang, isDown, isDown and teammateUp(status, mask), isDown and modeDown(lang))
    if ghost and ghost ~= "" then -- "": the mode draws its own
        local y = GHOST_STRIP_Y
        stripText(text, origin, ghost, CANVAS_W / 2, y, INK)
    end
end

-- Lab knob ui_trace (isolated lab profile only): a line every 250 ms of what the run looks like
-- from here, and every gap of more than 150 ms between two calls.
local traceAt, traceLast = 0, nil
local function trace(status)
    local knobs = rawget(_G, "_NetfixLabKnobs")
    if not (type(knobs) == "table" and knobs.ui_trace and netfix.lab and netfix.lab()) then
        return
    end
    local now = clock()
    if traceLast and now - traceLast > 150 then
        Isaac.DebugString("LAN_NETWORK NETFIX_UI TRACE gap_ms=" .. (now - traceLast))
    end
    traceLast = now
    if now - traceAt < 250 then
        return
    end
    traceAt = now
    local player = localPlayer(status)
    local held = {}
    for index = -1, 4 do
        if Input.IsActionPressed(ButtonAction.ACTION_MAP, index) then
            held[#held + 1] = index
        end
    end
    local ok, epoch = pcall(native.net_floor_epoch)
    local menu = native.pause_menu_state and native.pause_menu_state() or {}
    Isaac.DebugString(
        string.format(
            "LAN_NETWORK NETFIX_UI TRACE t=%d waited=%s phase=%s prepared=%s tick=%s verified=%s epoch=%s stage=%d room=%s pause=%s owner=%s menu=%s/%s paused=%s frame=%d controller=%s map=%s down=%s ghost=%s",
            now,
            tostring(run.waited),
            tostring(status.phase),
            tostring(status.prepared),
            tostring(status.tick),
            tostring(status.verified),
            tostring(ok and epoch),
            Game():GetLevel():GetStage(),
            tostring(run.room),
            tostring(status.pause),
            tostring(status.pauseOwner),
            tostring(menu.page),
            tostring(menu.selection),
            tostring(Game():IsPaused()),
            Isaac.GetFrameCount(),
            tostring(player and player.ControllerIndex),
            table.concat(held, "+"),
            tostring(player and player:IsDead()),
            tostring(player and player:IsCoopGhost())
        )
    )
end

-- The host in a run: who it still waits for to load, then who left without loading (M.loadingStep).
-- At the bottom, one strip each, above the floor strip when that one shows.
local loading = {}
local function hostLoading(text, origin, status, floorShown)
    if
        status.hosting ~= 1
        or (status.phase ~= PHASE.running and status.phase ~= PHASE.loading)
        or type(netfix.loading) ~= "function"
    then
        loading = {}
        return
    end
    local waiting, gone, timedOut =
        M.loadingStep(loading, netfix.loading(), status.connected or 0, clock())
    local lang, mask = M.lang(), hidden()
    local y = floorShown and BOTTOM_STRIP_Y - STRIP_ROWS or BOTTOM_STRIP_Y
    for _, line in ipairs({
        M.loadingText(lang, waiting, mask) or false,
        M.loadingGoneText(lang, gone, timedOut, mask) or false,
    }) do
        if line then
            stripText(text, origin, line, CANVAS_W / 2, y, INK)
            y = y - STRIP_ROWS
        end
    end
end

-- Seam S85 (the menu is not shown, e.g. in a run): the run's labels and strips; after a game over on
-- a dedicated server, a strip at the bottom of the death screen says when it goes back to the lobby.
function M.overlay(text, origin, assets, character)
    colors()
    if type(assets) == "table" then
        measured[10] = assets[10] or measured[10]
    end
    local status = rawStatus()
    guarded("observe", noteSession, status)
    guarded("trace", trace, status)
    -- A mode's own pause menu under the run's strips and notes.
    local mode = rawget(_G, "_NetfixModePresentation")
    if type(mode) == "table" and type(mode.pauseOverlay) == "function" then
        guarded("mode-pause", mode.pauseOverlay)
    end
    local floorShown = guarded("run", inRun, text, origin, status, character)
    local module = modules["netfix/dedicated_host"]
    local remaining = module
        and type(module.guestExitRemaining) == "function"
        and module.guestExitRemaining()
    if remaining and remaining > 0 then
        local seconds = math.max(1, math.ceil(remaining / 1000))
        stripText(
            text,
            origin,
            T(M.lang(), "back_to_lobby", seconds),
            CANVAS_W / 2,
            BOTTOM_STRIP_Y,
            INK
        )
    end
    guarded("loading", hostLoading, text, origin, status, floorShown == true)
end

-- Seams S91, S92: the vote ring.
function M.voteCenter(cx, cy)
    return cx, cy - VOTE_LIFT - math.floor(hudOffset() * HUD_OFFSET_Y)
end
function M.voteLabel(font, scale, cx, y, votes, members, prefix)
    runColors()
    local line, waiting =
        M.voteText(M.lang(), prefix and "skip" or "restart", votes, members, hidden())
    if waiting then
        local small = 0.8 -- upstream's ring label size
        local width = font:GetStringWidthUTF8(waiting) * small
        shadowed(font, waiting, cx - width / 2, y + 10, small, MUTED)
    end
    return line, math.floor(cx - font:GetStringWidthUTF8(line) * scale / 2)
end

-- Seams S77, S93: the chat's prefixes and its panel.
function M.chatPrefix(message, number)
    return M.speakerPrefix(M.lang(), message, number)
end
function M.chatPanel(bounds)
    local status = rawStatus()
    if status.phase ~= PHASE.running or not status.prepared then
        return bounds
    end
    local huds = native.presentation_player_huds and native.presentation_player_huds() or {}
    return M.chatBounds(bounds, huds, Isaac.GetScreenWidth(), Isaac.GetScreenHeight())
end

-- Seam S73: the pause banner.
function M.pauseLine(number)
    return M.pauseBanner(M.lang(), number)
end

-- Seam S90: each shown player's mark on the minimap, in the player's colour, from this frame's
-- native minimap views (native.presentation_minimap: the cell grid's origin, pitch, clip, alpha,
-- dimension) and the seats' rooms (native.rooms_positions). The ImGui dots are off meanwhile
-- (core/netfix/ui.h). Players sharing a room are spread as upstream spreads its dots.
-- The minimap's own "you are here" room (gfx/ui/minimap1.anm2 RoomCurrent, 7 x 6 pixels whose centre
-- is 6, 5.5 from the render position), smaller, in the player's colour with a dark rim. The game
-- has no player mark of its own (lab sprite probe: minimap_icons.anm2 has no player icon).
local MARK = {
    path = "gfx/ui/minimap1.anm2",
    animation = "RoomCurrent",
    frame = 0,
    scale = 0.5,
    cx = 6,
    cy = 5.5,
}
local GRID = 13 -- core/level_grid.h width
local mark, markCentre
local function markSprite()
    if mark == nil then
        local spec = MARK
        mark = Sprite()
        mark:Load(spec.path, true)
        mark:SetFrame(spec.animation, spec.frame or 0)
        mark.Scale = Vector(spec.scale or 1, spec.scale or 1)
        markCentre = Vector((spec.cx or 0) * (spec.scale or 1), (spec.cy or 0) * (spec.scale or 1))
        if mark:GetAnimation() ~= spec.animation then
            Isaac.DebugString(
                "LAN_NETWORK NETFIX_UI ERROR mark " .. spec.path .. " " .. spec.animation
            )
            mark = false
        end
    end
    return mark or nil
end
local function drawMark(sprite, x, y, rgb, alpha)
    local at = Vector(x, y) - markCentre
    sprite.Color = Color(0, 0, 0, 0.85 * alpha, 0.08, 0.06, 0.05)
    for _, d in ipairs({ { -1, 0 }, { 1, 0 }, { 0, -1 }, { 0, 1 } }) do
        sprite:Render(at + Vector(d[1], d[2]))
    end
    sprite.Color = Color(0, 0, 0, alpha, rgb[1] / 255, rgb[2] / 255, rgb[3] / 255)
    sprite:Render(at)
end
local function marks()
    local status = rawStatus()
    if not status.prepared then
        return
    end
    local sprite = markSprite()
    if not sprite then
        return
    end
    local mask = hidden()
    local positions = native.rooms_positions()
    for _, map in pairs(native.presentation_minimap()) do
        local rooms, order = {}, {}
        for seat = 0, math.min(status.players or 0, roster and roster.MAX or native.max_players) - 1 do
            local at = positions[tostring(seat)]
            if
                at
                and at.dimension == map.dimension
                and at.index >= 0
                and at.index < GRID * GRID
                and (not roster or roster.shown(seat, mask))
            then
                if not rooms[at.index] then
                    rooms[at.index] = {}
                    order[#order + 1] = at.index
                end
                table.insert(rooms[at.index], seat)
            end
        end
        for _, index in ipairs(order) do
            local seats = rooms[index]
            local cx = map.x + (index % GRID) * map.cellWidth
            local cy = map.y + (index // GRID) * map.cellHeight
            for place, seat in ipairs(seats) do
                local x, y = cx, cy
                if #seats > 1 then
                    x = x + ((place - 1) % 2) * 4 - 2
                    y = y + ((place - 1) // 2) * 4 - 2
                end
                if x >= map.left and x <= map.right and y >= map.top and y <= map.bottom then
                    local number = roster and roster.number(seat, mask) or seat + 1
                    drawMark(sprite, x, y, M.playerColor(number), map.alpha)
                end
            end
        end
    end
end
function M.minimap()
    guarded("minimap", marks)
end

_G._NetfixUi = M
Isaac.DebugString("LAN_NETWORK NETFIX_UI loaded")
return M
