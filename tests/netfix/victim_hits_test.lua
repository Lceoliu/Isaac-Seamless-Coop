-- Offline test of our embedded Lua modules: src/netfix/lua/channel.lua (receive by kind),
-- src/netfix/lua/victim_hits.lua (report, verdict and scope codecs, host decision),
-- src/netfix/lua/hurt_feedback.lua (local hurt presentation) and src/netfix/lua/product.lua.
-- Usage: lua5.3 victim_hits_test.lua <directory of src/netfix/lua>
local directory = assert(arg[1], "directory of the netfix Lua modules")

local function stubs(enabled)
    local callbacks = {}
    _G.Isaac = {
        AddCallback = function(_, id, fn)
            callbacks[#callbacks + 1] = { id = id, fn = fn }
        end,
        DebugString = function() end,
        GetFrameCount = function()
            return 0
        end,
        GetTime = function()
            return 0
        end,
    }
    _G.ModCallbacks = setmetatable({}, {
        __index = function(_, key)
            return key
        end,
    })
    _G.EntityType = { ENTITY_PROJECTILE = 9, ENTITY_PLAYER = 1, ENTITY_FAMILIAR = 3 }
    _G.EntityFlag = { FLAG_FRIENDLY = 1, FLAG_CHARM = 2 }
    local received = {}
    _G._IsaacLan = {
        netfix = {
            enabled = function(name)
                return enabled and (name == "victim_hits" or name == "victim_contact")
            end,
            -- registered script kinds and experimental kinds (net/netfix/kinds.h)
            kind = function(kind)
                if kind == 0x20 then
                    return "victim_hit_report"
                end
                if kind == 0x21 then
                    return "victim_hit_verdict"
                end
                if kind == 0x23 then
                    return "victim_contact_report"
                end
                if kind == 0x24 then
                    return "victim_contact_verdict"
                end
                if kind == 0x25 then
                    return "victim_contact_touch"
                end
                if kind == 0x22 then
                    return "victim_hit_scope"
                end
                if kind >= 0xf0 and kind <= 0xfe then
                    return "experimental"
                end
            end,
            receive = function()
                local message = table.remove(received, 1)
                if message then
                    return table.unpack(message)
                end
            end,
        },
    }
    return callbacks, received
end
local function load(enabled)
    local callbacks, received = stubs(enabled)
    local native = _IsaacLan.netfix.receive
    local channel = assert(loadfile(directory .. "/channel.lua"))()
    local feedback = assert(loadfile(directory .. "/hurt_feedback.lua"))()
    _G._IsaacLanModules = { ["netfix/hurt_feedback"] = feedback }
    local module = assert(loadfile(directory .. "/victim_hits.lua"))()
    local contact = assert(loadfile(directory .. "/victim_contact.lua"))()
    return module, callbacks, received, channel, native, feedback, contact
end
local failures = 0
local function expect(condition, what)
    if not condition then
        failures = failures + 1
        io.stderr:write("FAIL " .. what .. "\n")
    end
end

-- Off: nothing registered, receive() is still the native function.
local off, offCallbacks, _, _, native, offFeedback, offContact = load(false)
expect(next(offCallbacks) == nil, "switch off registers no callback")
expect(off.encode == nil and off.decide == nil, "switch off exports nothing")
expect(
    offContact.decide == nil and next(offContact.counters) == nil,
    "victim_contact off exports nothing"
)
expect(_IsaacLan.netfix.receive == native, "receive untouched without a handler")
expect(
    offFeedback.start == nil and rawget(_G, "_NetfixHurtPresent") == nil,
    "switch off: no hurt feedback"
)

-- Channel: per-kind handlers; other kinds stay with receive(), in order.
local M, callbacks, received, _, _, F, C = load(true)
expect(#callbacks >= 8, "switch on registers its callbacks and the channel's dispatch")
local seen = {}
_IsaacLan.netfix.on(0xf4, function(slot, bytes, reliable, kind)
    seen[#seen + 1] = { slot, bytes, reliable, kind }
end)
expect(not pcall(_IsaacLan.netfix.on, 0xf4, function() end), "a second handler for a kind fails")
expect(not pcall(_IsaacLan.netfix.on, 0x05, function() end), "a channel-owned kind is refused")
expect(not pcall(_IsaacLan.netfix.on, 0x22, function() end), "an unregistered kind is refused")
expect(
    not pcall(_IsaacLan.netfix.on, 0x21, function() end),
    "the verdict kind belongs to victim_hits"
)
received[#received + 1] = { 1, 0xf2, "a", true }
received[#received + 1] = { 1, 0xf4, "s", false }
received[#received + 1] = { 1, 0xf3, "b", true }
local slot, kind, payload = _IsaacLan.netfix.receive()
expect(slot == 1 and kind == 0xf2 and payload == "a", "first unsubscribed message")
expect(
    #seen == 1 and seen[1][2] == "s" and seen[1][4] == 0xf4,
    "subscribed kind went to its handler"
)
slot, kind, payload = _IsaacLan.netfix.receive()
expect(slot == 1 and kind == 0xf3 and payload == "b", "second unsubscribed message")
expect(_IsaacLan.netfix.receive() == nil, "inbox empty")

-- Codec: round trip, wrong sizes rejected.
local report =
    { id = 123456, seq = 4242, px = 320.5, py = 280.25, sx = 305.5, sy = 280, ms = 98765.5 }
local bytes = M.encode(report)
expect(#bytes == 36, "report is 36 bytes, got " .. #bytes)
local back = M.decode(bytes)
for key, value in pairs(report) do
    expect(back and math.abs(back[key] - value) < 1e-3, "round trip " .. key)
end
expect(M.decode(bytes .. "x") == nil and M.decode("") == nil and M.decode(nil) == nil, "bad sizes")
-- The report kind never reaches receive().
received[#received + 1] = { 1, 0x20, bytes, true }
expect(_IsaacLan.netfix.receive() == nil, "report kind taken by victim_hits")

-- Decision. Player history: frame -> position and the newest input sequence received by then.
local player = {}
for frame = 100, 120 do
    player[frame] = { x = 320, y = 280, seq = 4200 + (frame - 100) * 2 }
end
local function entry(offset, last)
    local e = { last = last or 120, pos = {}, inScope = true }
    for frame = 100, e.last do
        e.pos[frame] = { x = 320 + offset - (frame - 110) * 7, y = 280 }
    end
    return e
end
-- seq 4220 is first reached at frame 110: the projectile is 0 units from the copy there.
local ok, reason, distance, frames, gone = M.decide({ seq = 4220 }, entry(0), player, 15, 120, true)
expect(
    ok and reason == 0 and math.abs(distance - -15) < 1e-6 and frames == 0 and not gone,
    "accepted at the reported input"
)
ok, reason, distance = M.decide({ seq = 4220 }, entry(80), player, 15, 120, true)
expect(not ok and reason == 3 and distance > M.BOUND, "too far: rejected")
ok, reason = M.decide({ seq = 4220 }, nil, player, 15, 120, true)
expect(not ok and reason == 1, "unknown projectile")
local resolved = entry(0)
resolved.resolved = true
ok, reason = M.decide({ seq = 4220 }, resolved, player, 15, 120, true)
expect(not ok and reason == 4, "already resolved")
local flagged = entry(0)
flagged.inScope = false
ok, reason = M.decide({ seq = 4220 }, flagged, player, 15, 120, true)
expect(not ok and reason == 5, "out of scope stays native")
-- Gone: last seen at frame 112, checked on the stored positions while within the expiry.
ok, reason, distance, frames, gone = M.decide({ seq = 4220 }, entry(0, 112), player, 15, 118, false)
expect(ok and reason == 0 and gone and frames == 6, "gone within the expiry: plausible, accepted")
ok, reason, _, _, gone = M.decide({ seq = 4220 }, entry(80, 112), player, 15, 118, false)
expect(not ok and reason == 3 and gone, "gone and too far: rejected")
-- Gone before the frame that consumed the reported input (seq 4236 -> frame 118): checked where
-- it ended (frames 109-112), not around frame 118 where it has no positions.
ok, reason = M.decide({ seq = 4236 }, entry(0, 112), player, 15, 119, false)
expect(ok and reason == 0, "gone before the consuming frame: checked at its last frames")
ok, reason = M.decide({ seq = 4220 }, entry(0, 112), player, 15, 112 + M.EXPIRE_FRAMES + 1, false)
expect(not ok and reason == 2, "gone and expired")
-- A sequence the host has not seen yet: the latest frame is used.
ok, reason = M.decide({ seq = 9999 }, entry(70), player, 15, 120, true)
expect(ok and reason == 0, "future sequence uses the newest frame")

-- Verdict (v2): codec, and what a hidden replica does.
local verdict = M.decodeVerdict(M.encodeVerdict(123456, true, 0, 1))
expect(
    verdict
        and verdict.id == 123456
        and verdict.accepted
        and verdict.reason == 0
        and verdict.outcome == 1,
    "verdict round trip"
)
verdict = M.decodeVerdict(M.encodeVerdict(77, false, 3))
expect(verdict and not verdict.accepted and verdict.reason == 3, "rejection round trip")
expect(#M.encodeVerdict(1, true, 0, 2) == 11, "verdict is 11 bytes (v3)")
expect(M.decodeVerdict("short") == nil and M.decodeVerdict(nil) == nil, "bad verdict sizes")
local T = M.VERDICT_TIMEOUT_MS
expect(M.hideState({ at = 1000 }, 1000 + T) == "keep", "pending within the timeout")
expect(M.hideState({ at = 1000 }, 1001 + T) == "timeout", "no verdict in time")
expect(M.hideState({ at = 1000, verdict = true }, 5000) == "keep", "accepted stays hidden")
expect(M.hideState({ at = 1000, verdict = false }, 1001) == "show", "rejected: shown again")
-- The verdict kind never reaches receive().
received[#received + 1] = { 0, 0x21, M.encodeVerdict(5, true, 0), true }
expect(_IsaacLan.netfix.receive() == nil, "verdict kind taken by victim_hits")

-- Scope announcements (v4): out-of-scope host identities, at most 64 per message.
local ids = {}
for i = 1, 130 do
    ids[i] = 1000 + i
end
local messages = M.encodeScope(ids)
expect(#messages == 3 and #messages[1] == 64 * 8 and #messages[3] == 2 * 8, "scope split 64/64/2")
local back = {}
for _, bytes in ipairs(messages) do
    for _, id in ipairs(assert(M.decodeScope(bytes))) do
        back[#back + 1] = id
    end
end
expect(#back == 130 and back[1] == 1001 and back[130] == 1130, "scope round trip")
expect(#M.encodeScope({}) == 0, "nothing to announce: no message")
expect(
    M.decodeScope("") == nil and M.decodeScope("1234567") == nil and M.decodeScope(nil) == nil,
    "bad scope sizes"
)
expect(M.decodeScope(string.rep("\0", 8 * 65)) == nil, "more than 64 ids rejected")
received[#received + 1] = { 0, 0x22, M.encodeScope({ 7 })[1], true }
expect(_IsaacLan.netfix.receive() == nil, "scope kind taken by victim_hits")

-- victim_contact v1: scope, contact classification, guest gating, host decision, codecs.
local enemy = { npc = true, boss = false, type = 10, friendly = false, damage = 1, dead = false }
expect(C.inScope(enemy), "a plain enemy is in scope")
local function with(field, value)
    local copy = {}
    for k, v in pairs(enemy) do
        copy[k] = v
    end
    copy[field] = value
    return copy
end
expect(not C.inScope(with("boss", true)), "bosses stay native")
expect(not C.inScope(with("friendly", true)), "friendly or charmed enemies stay native")
expect(not C.inScope(with("damage", 0)), "no contact damage: out of scope")
expect(not C.inScope(with("dead", true)), "dead: out of scope")
expect(not C.inScope(with("type", 213)), "denylist: Mom's Hand")
expect(not C.inScope(with("npc", false)), "not an NPC")
expect(
    C.isContact(0, 18) and not C.isContact(0, 9) and not C.isContact(0, 1000),
    "contact: enemy source only"
)
expect(
    not C.isContact(1 << 2, 18) and not C.isContact(1 << 3, 18),
    "explosion or laser from an enemy: not contact"
)
expect(C.shouldReport(-1, 0, 1000, 0, nil), "touching, no cooldown: report")
expect(not C.shouldReport(0.5, 0, 1000, 0, nil), "apart: no report")
expect(not C.shouldReport(-1, 12, 1000, 0, nil), "invincible in the view: no report")
expect(not C.shouldReport(-1, 0, 1500, 2000, nil), "within the local cooldown: no report")
expect(not C.shouldReport(-1, 0, 3000, 2000, false), "announced untouchable: no report")
expect(
    C.shouldReport(-1, 0, 3000, 2000, nil),
    "sustained contact: reports again after both cooldowns"
)
local touch = C.encodeTouch({ { 5, false }, { 6, true } })
local back = assert(C.decodeTouch(touch[1]))
expect(
    #touch == 1 and back[1][1] == 5 and back[1][2] == false and back[2][2] == true,
    "touch codec"
)
expect(C.decodeTouch("123") == nil and C.decodeTouch("") == nil, "bad touch sizes")
expect(
    C.PROBE.touchingClasses[1]
        and C.PROBE.touchingClasses[2]
        and C.PROBE.touchingClasses[4]
        and not C.PROBE.touchingClasses[0]
        and not C.PROBE.touchingClasses[3],
    "touchingClasses: ENTCOLL_PLAYERONLY (1), PLAYEROBJECTS (2), ALL (4)"
)
local tmap = C.applyTouch({}, { { 5, false }, { 6, false } })
expect(tmap[5] == false and tmap[6] == false, "touch off: untouchable")
C.applyTouch(tmap, { { 5, true } })
expect(
    tmap[5] == nil and tmap[6] == false,
    "touch on again: no entry (round 10 probe: it stayed false)"
)
-- Lost-damage ledger: episodes of cancelled calls, matched by reports within 30 frames.
local episodes, rframes = {}, {}
local _, opened = C.ledger.cancelled(episodes, "1:7", 100, { id = 7 })
expect(opened, "first cancel opens an episode")
for frame = 101, 110 do
    _, opened = C.ledger.cancelled(episodes, "1:7", frame, { id = 7 })
end
expect(not opened, "contact every frame: one episode")
_, opened = C.ledger.cancelled(episodes, "1:7", 114, { id = 7 })
expect(opened, "a gap of more than 2 frames: a new episode")
rframes["1:7"] = { 125 }
local due = C.ledger.due(episodes, rframes, 141)
expect(#due == 1 and due[1].matched and due[1].calls == 11, "first episode matched by the report")
due = C.ledger.due(episodes, rframes, 200)
expect(
    #due == 1 and due[1].matched and episodes["1:7"] == nil,
    "second episode also within the window"
)
C.ledger.cancelled(episodes, "1:8", 300, { id = 8 })
due = C.ledger.due(episodes, rframes, 320)
expect(#due == 0, "not due inside the window")
due = C.ledger.due(episodes, rframes, 331)
expect(#due == 1 and not due[1].matched, "no report: unmatched")
-- Mixed number types: a report's id arrives as a double (`>d`), the damage side's id is the
-- integer combat_identity returns. Concatenating the raw double gives "1:9.0" (the bug: a
-- report never matched); decode() and key() give "1:9" on both sides.
expect(1 .. ":" .. 9.0 == "1:9.0", "the hazard: a double concatenates as 9.0")
expect(C.key(1, 9) == "1:9" and C.key(1, 9.0) == "1:9", "key: same for 9 and 9.0")
expect(C.key(1.0, 9.0) == C.key(1, 9), "key: slot normalised too")
expect(math.type(C.normalId(9.0)) == "integer" and C.normalId(9.5) == 9.5, "normalId")
local decoded =
    assert(C.decode(C.encode({ id = 9, seq = 1, px = 0, py = 0, ex = 0, ey = 0, ms = 0 })))
expect(math.type(decoded.id) == "integer" and decoded.id == 9, "decode: id is an integer")
expect(
    math.type(assert(C.decodeVerdict(C.encodeVerdict(9, true, 0, 1))).id) == "integer"
        and math.type(assert(C.decodeTouch(C.encodeTouch({ { 9, true } })[1]))[1][1])
            == "integer",
    "verdict and touch ids decoded as integers"
)
do
    local mixedEpisodes, mixedReports = {}, {}
    C.ledger.cancelled(mixedEpisodes, C.key(1, 9), 500, { id = 9 }) -- integer, damage side
    mixedReports[C.key(1, decoded.id)] = { 505 } -- decoded report side
    local rawFloat = string.unpack(">d", string.pack(">d", 9))
    expect(math.type(rawFloat) == "float" and C.key(1, rawFloat) == "1:9", "raw double keyed as 9")
    local mixedDue = C.ledger.due(mixedEpisodes, mixedReports, 600)
    expect(
        #mixedDue == 1 and mixedDue[1].matched,
        "a decoded (double) report matches the integer episode"
    )
end
-- Each episode keeps the host's minimum clearance over its calls and its first value.
do
    local e2 = {}
    C.ledger.cancelled(e2, "1:3", 10, { id = 3, clearance = -0.5 })
    C.ledger.cancelled(e2, "1:3", 11, { id = 3, clearance = -3 })
    C.ledger.cancelled(e2, "1:3", 12, { id = 3, clearance = -1 })
    C.ledger.cancelled(e2, "1:3", 13, { id = 3 })
    local list = C.ledger.flush(e2, {})
    expect(
        #list == 1
            and list[1].minClearance == -3
            and list[1].details.clearance == -0.5
            and list[1].calls == 4
            and not list[1].matched,
        "episode: minimum and first clearance; flush settles an open episode"
    )
    expect(next(e2) == nil, "flush empties the ledger")
end
expect(
    C.ledgerLine({ cancel_matched = 2, cancel_episodes = 3, other = 1 })
        == "cancel_episodes=3 cancel_matched=2 cancel_unmatched=0 native_kept_no_id=0",
    "ledger line: the four counters in order"
)
local creport =
    assert(C.decode(C.encode({ id = 77, seq = 50, px = 1, py = 2, ex = 3, ey = 4, ms = 9 })))
expect(
    creport.id == 77 and creport.seq == 50 and creport.ex == 3 and #C.encode(creport) == 36,
    "contact report codec"
)
local cverdict = assert(C.decodeVerdict(C.encodeVerdict(77, true, 0, 2)))
expect(cverdict.accepted and cverdict.outcome == 2, "contact verdict codec")
-- Host decision: player at (0,0) size 10, enemy size 13 approaching along x.
local cplayer, cpos = {}, {}
for frame = 100, 120 do
    cplayer[frame] = { x = 0, y = 0, seq = frame }
    cpos[frame] = { x = 150 - (frame - 100) * 7, y = 0, speed = 7, touch = true }
end
local centry = { pos = cpos, last = 120, size = 13, inScope = true }
local ok, why, best = C.decide({ seq = 117 }, centry, cplayer, 10, 120, true)
expect(ok and why == 0 and best < 0, "touching around the consumed frame: accepted")
ok, why = C.decide({ seq = 101 }, centry, cplayer, 10, 120, true)
expect(not ok and why == 3, "far at the consumed frame: too far")
local airborne = { pos = {}, last = 120, size = 13, inScope = true }
for frame, e in pairs(cpos) do
    airborne.pos[frame] = { x = e.x, y = e.y, speed = e.speed, touch = false }
end
ok, why = C.decide({ seq = 117 }, airborne, cplayer, 10, 120, true)
expect(not ok and why == 10, "not touchable in the window: rejected")
ok, why = C.decide(
    { seq = 115 },
    { pos = cpos, last = 120, size = 13, inScope = false },
    cplayer,
    10,
    120,
    true
)
expect(not ok and why == 5, "out of scope: stays native")
ok, why = C.decide({ seq = 115 }, centry, cplayer, 10, 140, false)
expect(not ok and why == 2, "gone too long: expired")
ok, why = C.decide({ seq = 115 }, nil, cplayer, 10, 120, true)
expect(not ok and why == 1, "unknown enemy")
-- A charger: 15 units/frame widens the bound to 40 + 3 x 15.
local fast = { pos = {}, last = 120, size = 13, inScope = true }
for frame = 100, 120 do
    fast.pos[frame] = { x = 23 + 70, y = 0, speed = 15, touch = true }
end
ok, why = C.decide({ seq = 115 }, fast, cplayer, 10, 120, true)
expect(ok and why == 0, "fast enemy: speed widens the bound")
received[#received + 1] = { 0, 0x24, C.encodeVerdict(5, true, 0, 1), true }
expect(_IsaacLan.netfix.receive() == nil, "contact verdict kind taken by victim_contact")

-- Lab knobs (v3): forced rejections and late verdicts, by report count.
local knobs = { reject_every = 3, delay_every = 4, delay_ms = 900 }
local reject, delay = M.forced(knobs, 3)
expect(reject and delay == 0, "every 3rd report rejected")
reject, delay = M.forced(knobs, 4)
expect(not reject and delay == 900, "every 4th verdict delayed")
reject, delay = M.forced(nil, 3)
expect(not reject and delay == 0, "no knobs: nothing forced")
expect(M.REASONS[9] == "forced", "reason 9 is forced")

-- Local hurt presentation (v3): what the guest can tell from its view, and what it shows.
expect(F.ignoredCause(0, false) == nil, "nothing in the view: start")
expect(F.ignoredCause(12, false) == 1, "invincibility running: do not start")
expect(F.ignoredCause(0, true) == 2, "Holy Mantle up: do not start")
local cooldown, hit = F.shown(0, 0, false, nil, 10)
expect(cooldown == F.COOLDOWN and hit == 0, "first frame: full cooldown, Hit frame 0")
cooldown, hit = F.shown(8, 59, true, 0, 10)
expect(
    cooldown == F.COOLDOWN - 8 and hit == 4,
    "host's hurt arrives: the earlier local state stays"
)
cooldown, hit = F.shown(30, 20, true, 9, 10)
expect(cooldown == 20 and hit == 10, "host's cooldown lower: shown; Hit never goes back")
cooldown, hit = F.shown(70, 5, true, nil, 10)
expect(cooldown == 0 and hit == nil, "local countdown over: the host's late blink is not restarted")

-- Corrections (v3): which verdicts stop a running local presentation.
local stopped = 0
_G.SFXManager = function()
    return {
        Play = function() end,
        Stop = function()
            stopped = stopped + 1
        end,
    }
end
local me = {
    GetDamageCooldown = function()
        return 0
    end,
    GetEffects = function()
        return {
            HasCollectibleEffect = function()
                return false
            end,
        }
    end,
}
expect(F.start(1, 1, me, 1000) and F.active(), "contact with nothing in the view: started")
F.verdict(1, false, 0, 1100, 3)
expect(not F.active() and stopped == 1, "rejected (too far): stopped at once, sound stopped")
expect(F.start(2, 1, me, 2000), "second contact started")
F.verdict(2, true, 2, 2100, 0)
expect(not F.active() and stopped == 2, "accepted without damage: stopped at once")
expect(F.start(3, 1, me, 3000), "out-of-scope contact started")
F.verdict(3, false, 0, 3100, 5)
expect(F.active() and F.counters.wait_native == 1, "out of scope: waits for the host's native hurt")
F.frame(3400, M.VERDICT_TIMEOUT_MS)
expect(F.active(), "still waiting within the timeout")
F.frame(3501, M.VERDICT_TIMEOUT_MS)
expect(not F.active() and F.counters.end_4 == 1, "no hurt from the host in time: stopped")

-- Both modules: a projectile report and a contact report join one presentation (ids are distinct
-- host identities); a correction for one does not stop it while the other is pending or took
-- damage; with no verdicts the timeout still ends it.
local plays = 0
_G.SFXManager = function()
    return {
        Play = function()
            plays = plays + 1
        end,
        Stop = function() end,
    }
end
expect(
    F.start(101, 1, me, 10000) and F.start(202, 1, me, 10005),
    "projectile then contact: one presentation"
)
expect(plays == 1 and F.counters.joined == 1, "one sound for both")
F.verdict(202, false, 0, 10100, 3)
expect(
    F.active() and F.counters.kept_other_report == 1,
    "contact rejected, projectile pending: keeps running"
)
F.verdict(101, true, 1, 10120, 0)
F.frame(10700, M.VERDICT_TIMEOUT_MS)
expect(F.active(), "projectile took damage: no timeout stop")
F.verdict(999, false, 0, 10130, 3)
expect(F.active(), "a verdict for an unrelated id changes nothing")
-- reset: end it the way present() would not here (no player): a correction for the damaged id is
-- not possible, so start fresh after the timeout path below with a new pair.
F.verdict(101, true, 2, 10140, 0)
expect(F.active(), "a damaged id stays damaged")
local before = F.counters.end_4 or 0
-- Reverse order and no verdicts at all: the timeout ends it, nothing is stuck.
local fresh = assert(loadfile(directory .. "/hurt_feedback.lua"))()
expect(fresh.start(303, 1, me, 20000) and fresh.start(404, 1, me, 20001), "contact then projectile")
fresh.frame(20400, M.VERDICT_TIMEOUT_MS)
expect(fresh.active(), "pending within the timeout")
fresh.frame(20501, M.VERDICT_TIMEOUT_MS)
expect(
    not fresh.active() and fresh.counters.end_4 == 1,
    "no verdicts: timeout ends the joined presentation"
)
expect(fresh.start(505, 1, me, 21000) and fresh.start(606, 1, me, 21001), "new pair")
fresh.verdict(606, true, 2, 21100, 0)
expect(fresh.active(), "one corrected, the other pending: running")
fresh.verdict(505, false, 0, 21110, 3)
expect(not fresh.active() and fresh.counters.end_2 == 1, "both corrected: stopped")
expect((F.counters.end_4 or 0) == before, "no stray timeout")

-- Product identity (netfix/product): nothing in a test build; in the product build the global hook
-- of seam S39 draws one line with the menu's text helper.
local plain = assert(loadfile(directory .. "/product.lua"))()
expect(plain.line == nil and rawget(_G, "_NetfixMenuText") == nil, "test build: no menu hook")
_G.KColor = function(...)
    return { ... }
end
_G.Options = { Language = "zh" }
_IsaacLan.netfix.product = true
_IsaacLan.netfix.product_name, _IsaacLan.netfix.product_name_zh =
    "Seamless Coop", "Seamless Coop"
_IsaacLan.netfix.version = "1.0.0+coop.28"
_IsaacLan.netfix.display_version = "v1.0.0"
local product = assert(loadfile(directory .. "/product.lua"))()
expect(
    product.line(true, "Seamless Coop", "Seamless Coop", "v") == "Seamless Coop v"
        and product.line(false, "Seamless Coop", "Seamless Coop", "v")
            == "Seamless Coop v",
    "product line by language"
)
local drawn = {}
local function draw(value, x, y, size)
    drawn[#drawn + 1] = { value, x, y, size }
end
_NetfixMenuText(draw, function(value)
    return value -- the menu shows its Chinese source text
end)
expect(
    #drawn == 1 and drawn[1][1] == "Seamless Coop v1.0.0" and drawn[1][4] == 10,
    "Chinese menu: Chinese name"
)
_NetfixMenuText(draw, function(value)
    return value == "返回" and "Back" or value
end)
expect(drawn[2][1] == "Seamless Coop v1.0.0", "English menu: English name")
_NetfixMenuText(function()
    error("broken helper")
end)
expect(true, "a failing helper does not raise")
expect(getmetatable(_G) == nil, "_G untouched")
_IsaacLan.netfix.product = nil

-- victim_contact host ledger through its callbacks: a guest's report (id sent as a double) and the
-- native contact calls on that guest's player (id from combat_identity, an integer) form one
-- matched episode; contact with no report is unmatched with the host's minimum clearance; the
-- run end logs one LEDGER line.
do
    local hostCallbacks, inbox = stubs(true)
    local traces, logged, frame = {}, {}, 0
    _G.Isaac.DebugString = function(text)
        logged[#logged + 1] = text
    end
    _G.Game = function()
        return {
            GetFrameCount = function()
                return frame
            end,
        }
    end
    _G.EntityRef = function(e)
        return { Entity = e }
    end
    _G.EntityPtr = function(e)
        return { Ref = e }
    end
    local function vec(x, y)
        return {
            X = x,
            Y = y,
            Distance = function(a, b)
                return math.sqrt((a.X - b.X) ^ 2 + (a.Y - b.Y) ^ 2)
            end,
        }
    end
    local guestPlayer = { Position = vec(0, 0), Size = 10 }
    function guestPlayer:ToPlayer()
        return self
    end
    local gaper = { Type = 10, Variant = 0, CollisionDamage = 1, HitPoints = 10, Size = 13 }
    gaper.Position = vec(22, 0)
    function gaper:ToNPC()
        return {
            IsBoss = function()
                return false
            end,
        }
    end
    function gaper:HasEntityFlags()
        return false
    end
    function gaper:IsDead()
        return false
    end
    function gaper:GetData()
        return {}
    end
    function gaper:GetSprite()
        return "sprite"
    end
    local n = _IsaacLan.netfix
    n.effective = function()
        return true
    end
    n.send = function()
        return true
    end
    n.trace = function(name, slot, ...)
        traces[#traces + 1] = { name = name, slot = slot, v = { ... } }
    end
    _IsaacLan.api_info = function()
        return { active = 1, authority = 1, players = 2, ready = 1 }
    end
    _IsaacLan.player_owner = function()
        return 2 -- seat 1
    end
    _IsaacLan.combat_identity = function()
        return 9 -- an integer host identity
    end
    assert(loadfile(directory .. "/channel.lua"))()
    _G._IsaacLanModules = { ["netfix/hurt_feedback"] = {} }
    local hostContact = assert(loadfile(directory .. "/victim_contact.lua"))()
    local function fireAll(id, ...)
        for _, entry in ipairs(hostCallbacks) do
            if entry.id == id then
                entry.fn(nil, ...)
            end
        end
    end
    local function update(at)
        frame = at
        fireAll("MC_POST_UPDATE")
    end
    local function touch(at, x)
        frame = at
        gaper.Position = vec(x, 0)
        local cancelled = false
        for _, entry in ipairs(hostCallbacks) do
            if entry.id == "MC_ENTITY_TAKE_DMG" then
                cancelled = cancelled
                    or entry.fn(nil, guestPlayer, 1, 0, {
                            Entity = gaper,
                            Type = 10,
                        }, 30)
                        == false
            end
        end
        return cancelled
    end
    update(100)
    inbox[#inbox + 1] = {
        1,
        0x23,
        hostContact.encode({ id = 9, seq = 1, px = 0, py = 0, ex = 22, ey = 0, ms = 1 }),
        true,
    }
    update(101)
    expect(touch(102, 22) and touch(103, 20) and touch(104, 21), "native contact cancelled")
    update(140)
    expect(
        (hostContact.counters.cancel_matched or 0) == 1
            and (hostContact.counters.cancel_unmatched or 0) == 0,
        "report with a double id matched the integer episode"
    )
    touch(200, 22.5)
    touch(201, 18)
    update(240)
    local unmatched
    for _, t in ipairs(traces) do
        if t.name == "contact_episode" and t.v[2] == 0 then
            unmatched = t
        end
    end
    expect(
        unmatched
            and unmatched.slot == 1
            and unmatched.v[1] == 9
            and math.abs(unmatched.v[5] - -5) < 1e-9
            and math.abs(unmatched.v[8] - -0.5) < 1e-9,
        "unmatched episode traced with the host's minimum and first clearance"
    )
    touch(300, 21) -- still open at the run end
    fireAll("MC_POST_GAME_END", true)
    local line
    for _, text in ipairs(logged) do
        line = text:match("LEDGER reason=game_end (.*)$") or line
    end
    expect(
        line == "cancel_episodes=3 cancel_matched=1 cancel_unmatched=2 native_kept_no_id=0",
        "run end: one LEDGER line, open episode settled, got " .. tostring(line)
    )
    expect(hostContact.finishLedger("again") == nil, "ledger logged once per run")
end

if failures > 0 then
    os.exit(1)
end
print("netfix Lua modules: ok")
