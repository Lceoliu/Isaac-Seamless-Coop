-- netfix capability `victim_contact` v1 (outer docs/DESIGN_FEEL.md 2.15): enemy body contact decided
-- on the victim's screen. The guest decides "this enemy's body touches me" with the positions it
-- draws and reports it on the netfix channel (kind 0x23); for a capable guest's player the host
-- cancels the native contact damage in MC_ENTITY_TAKE_DMG (the collision itself, i.e. pushing and
-- everything the enemy does on touch, stays native), checks the report against its own history and
-- re-applies the damage natively with the enemy as the source; it answers every report (kind 0x24,
-- the verdict layout of victim_hits). The guest's local hurt presentation is netfix/hurt_feedback.
--
-- Embedded through netfix/build.cmake (seam S28) as module "netfix/victim_contact". With the switch
-- off it registers nothing and returns an empty table. No seam.
--
-- Scope v1: non-boss enemies (ToNPC, not FLAG_FRIENDLY / FLAG_CHARM, CollisionDamage > 0, alive),
-- minus the DENYLIST below. Everything else stays host-decided.
--
-- Engine facts the lab probe has to confirm are parameters (PROBE below); each is the round-10
-- assumption until then (outer DESIGN_FEEL 2.15, part 7).
--
-- Touchability (kind 0x25 victim_contact_touch, host -> capable guests): the guest's view has no
-- EntityCollisionClass (sync/entity_schema.lua; replicas are forced to ENTCOLL_NONE,
-- entity_codec.lua), so the host announces when an in-scope enemy stops or starts touching
-- players (airborne, burrowed, invulnerable phases) and the guest does not report an enemy
-- announced untouchable.
--
-- Lost-damage ledger (host): native contact damage cancelled for (slot, enemy) is grouped into
-- episodes (calls no more than EPISODE_GAP logic frames apart); an episode with no report from
-- that slot for that enemy within MATCH_FRAMES before or after is counted cancel_unmatched. Every
-- episode is traced (contact_episode) with the enemy's type and variant and the host's own
-- clearance between that enemy and that player: the minimum over the episode's cancelled calls
-- and the value at its first call. An unmatched episode whose minimum is barely below 0 is a
-- graze the guest's screen may well have missed ("dodged on its screen"); a deep one is damage
-- lost for another reason. The four ledger counters are logged in one line (LEDGER) at every
-- run end (MC_POST_GAME_END, MC_PRE_GAME_EXIT) and through M.ledgerLine() for the lab.
-- Enemy ids are host identities (integers); a report carries its id as a double (`>d`), so
-- decode() normalises it to an integer once, and M.key() builds the same "slot:id" string from
-- either number type.
local native = _IsaacLan
local netfix = native and native.netfix
local M = { counters = {} }
if not (netfix and netfix.enabled and netfix.enabled("victim_contact")) then
    return M
end

local KIND = 0x23 -- net/netfix/kinds.h victim_contact_report, reliable lane
local VERDICT_KIND = 0x24 -- victim_contact_verdict, host -> guest, reliable lane
local TOUCH_KIND = 0x25 -- victim_contact_touch, host -> guest, reliable lane
local TOUCH_FORMAT = ">dB" -- host identity, 1 touches players now / 0 does not; up to TOUCH_MAX
local TOUCH_MAX = 64
-- id (host identity of the enemy), the guest's newest sampled input sequence, drawn player x/y,
-- drawn enemy x/y, guest time (ms): the layout of victim_hit_report.
local FORMAT = ">dI4ffffd"
-- id, accepted (1/0), reason, outcome (0 not applied, 1 damage taken, 2 accepted without damage).
local VERDICT_FORMAT = ">dBBB"

-- Assumptions until the engine probe (each one is a field so the probe can fill it in).
local PROBE = {
    -- MC_ENTITY_TAKE_DMG damage flags that mean "not a body contact" even with an enemy source.
    -- DAMAGE_FIRE, EXPLOSION, LASER, ACID, SPIKES, POOP, TNT, PITFALL, CURSED_DOOR, CHEST, CRUSH.
    notContactFlags = (1 << 1)
        | (1 << 2)
        | (1 << 3)
        | (1 << 4)
        | (1 << 7)
        | (1 << 9)
        | (1 << 12)
        | (1 << 16)
        | (1 << 19)
        | (1 << 20)
        | (1 << 24),
    -- Used when no native call for that enemy was seen in the window (the census saw flags 0,
    -- amount = CollisionDamage); the countdown as victim_hits measured for projectiles.
    defaultFlags = 0,
    defaultCountdown = 30,
    -- EntityCollisionClass values that touch a player: ENTCOLL_PLAYERONLY (1),
    -- ENTCOLL_PLAYEROBJECTS (2), ENTCOLL_ALL (4).
    touchingClasses = { [1] = true, [2] = true, [4] = true },
}
M.PROBE = PROBE

local WINDOW = 3 -- logic frames either side of the frame that consumed the reported input
local HISTORY = 45 -- logic frames kept per enemy and per player
local EXPIRE_FRAMES = 8 -- a gone enemy's record still answers reports this long
local BOUND = 40 -- units: clearance allowed at the best frame of the window ...
local SPEED_FRAMES = 3 -- ... plus this many frames of the enemy's own speed (chargers)
local EPISODE_GAP = 2 -- logic frames: cancelled calls this close belong to one contact episode
local MATCH_FRAMES = 30 -- logic frames: a report this close to an episode matches it
local COOLDOWN_MS = 1000 -- the guest reports nothing for this long after a report (native: 30 ticks)
local VERDICT_TIMEOUT_MS = 500 -- as victim_hits: no verdict and no host hurt -> stop the presentation
-- Verdict reasons: 0 accepted, 1 unknown enemy, 2 expired (gone longer than EXPIRE_FRAMES), 3 too
-- far, 5 out of scope (stays native: boss, denylist, friendly, no contact damage), 7 the sender's
-- capability is not effective, 8 no player for the sender, 10 not touchable then (its collision
-- class did not touch players in the window: airborne, burrowed, invulnerable phase).
local REASONS = {
    [1] = "unknown",
    [2] = "expired",
    [3] = "too_far",
    [5] = "out_of_scope",
    [7] = "not_effective",
    [8] = "no_player",
    [10] = "not_touchable",
}
-- Enemies whose touch does more than damage, decided natively in v1 (entity types).
local DENYLIST = {
    [213] = "MOMS_HAND", -- grabs the player out of the room (compat/enemies/room_transitions.h)
    [287] = "MOMS_DEAD_HAND",
}
M.DENYLIST, M.REASONS = DENYLIST, REASONS
M.WINDOW, M.HISTORY, M.BOUND, M.SPEED_FRAMES, M.COOLDOWN_MS =
    WINDOW, HISTORY, BOUND, SPEED_FRAMES, COOLDOWN_MS

local owner = { Name = "Seamless Coop / victim_contact" }
local trace = netfix.trace or function() end
local function count(name)
    M.counters[name] = (M.counters[name] or 0) + 1
end
local function log(text)
    Isaac.DebugString("LAN_NETWORK NETFIX_CONTACT " .. text)
end
local function guarded(name, fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then
        count("error_" .. name)
        if (M.counters["error_" .. name] or 0) <= 5 then
            log("ERROR " .. name .. " " .. tostring(err))
        end
    end
end

-- Pure parts (tests/netfix/victim_hits_test.lua) ----------------------------------------------
-- An enemy id as the integer the host's identity counter gave it (a decoded double with an
-- integral value becomes that integer; anything else is returned unchanged).
local function normalId(id)
    return type(id) == "number" and math.tointeger(id) or id
end
M.normalId = normalId
-- The ledger key of (slot, enemy id), the same for 9 and 9.0.
function M.key(slot, id)
    return tostring(normalId(slot)) .. ":" .. tostring(normalId(id))
end
function M.encode(report)
    return string.pack(
        FORMAT,
        report.id,
        report.seq,
        report.px,
        report.py,
        report.ex,
        report.ey,
        report.ms
    )
end
function M.decode(bytes)
    if type(bytes) ~= "string" or #bytes ~= string.packsize(FORMAT) then
        return nil
    end
    local id, seq, px, py, ex, ey, ms = string.unpack(FORMAT, bytes)
    return { id = normalId(id), seq = seq, px = px, py = py, ex = ex, ey = ey, ms = ms }
end
function M.encodeVerdict(id, accepted, reason, outcome)
    return string.pack(VERDICT_FORMAT, id, accepted and 1 or 0, reason, outcome or 0)
end
function M.decodeVerdict(bytes)
    if type(bytes) ~= "string" or #bytes ~= string.packsize(VERDICT_FORMAT) then
        return nil
    end
    local id, accepted, reason, outcome = string.unpack(VERDICT_FORMAT, bytes)
    return { id = normalId(id), accepted = accepted == 1, reason = reason, outcome = outcome }
end
-- An enemy body in v1's scope, from plain values (both ends): { npc, boss, type, friendly,
-- damage (CollisionDamage), dead }.
function M.inScope(e)
    return e.npc == true
        and not e.boss
        and not e.friendly
        and not e.dead
        and (e.damage or 0) > 0
        and DENYLIST[e.type] == nil
end
-- Whether a damage call is an enemy body contact: the source is an enemy (type >= 10, not an
-- effect 1000) and none of the not-contact flags is set.
function M.isContact(flags, sourceType)
    return type(sourceType) == "number"
        and sourceType >= 10
        and sourceType ~= 1000
        and ((flags or 0) & PROBE.notContactFlags) == 0
end
-- Guest: report this contact now? clearance (drawn), viewCooldown (the player's damage cooldown in
-- the host's view), blockedUntil (local ms), touchable (false when the host announced the enemy
-- untouchable). Sustained contact reports again once the local cooldown and the view's cooldown
-- are both over, as natively a player inside an enemy is hit again when its invincibility ends.
function M.shouldReport(clearance, viewCooldown, now, blockedUntil, touchable)
    return clearance < 0
        and (viewCooldown or 0) == 0
        and now >= (blockedUntil or 0)
        and touchable ~= false
end
-- Touch announcements: { {id, touch}, ... } -> messages of at most TOUCH_MAX entries.
function M.encodeTouch(changes)
    local messages, parts = {}, {}
    for _, change in ipairs(changes) do
        parts[#parts + 1] = string.pack(TOUCH_FORMAT, change[1], change[2] and 1 or 0)
        if #parts == TOUCH_MAX then
            messages[#messages + 1] = table.concat(parts)
            parts = {}
        end
    end
    if #parts > 0 then
        messages[#messages + 1] = table.concat(parts)
    end
    return messages
end
function M.decodeTouch(bytes)
    local size = string.packsize(TOUCH_FORMAT)
    if
        type(bytes) ~= "string"
        or #bytes == 0
        or #bytes % size ~= 0
        or #bytes > size * TOUCH_MAX
    then
        return nil
    end
    local changes = {}
    for offset = 1, #bytes, size do
        local id, touch = string.unpack(TOUCH_FORMAT, bytes, offset)
        changes[#changes + 1] = { normalId(id), touch == 1 }
    end
    return changes
end
-- Guest: apply touch changes to the map id -> false (untouchable); touchable again = no entry.
function M.applyTouch(map, changes)
    for _, change in ipairs(changes) do
        if change[2] then
            map[change[1]] = nil
        else
            map[change[1]] = false
        end
    end
    return map
end
-- Ledger (host). episodes: key (M.key(slot, id)) -> list of episodes { first, last, calls,
-- details, minClearance }; reports: key -> list of report frames. cancelled(): one cancelled
-- native call, details.clearance = the host's clearance at that call (returns the episode and
-- whether it opened); due(): episodes whose match window is over, each with matched true / false,
-- removed from `episodes`; flush(): every open episode, at a run end.
M.ledger = {}
M.LEDGER_KEYS = { "cancel_episodes", "cancel_matched", "cancel_unmatched", "native_kept_no_id" }
function M.ledger.cancelled(episodes, key, frame, details)
    local list = episodes[key] or {}
    episodes[key] = list
    local e = list[#list]
    local clearance = details and details.clearance
    if e and frame - e.last <= EPISODE_GAP then
        e.last, e.calls = frame, e.calls + 1
        if clearance and (not e.minClearance or clearance < e.minClearance) then
            e.minClearance = clearance
        end
        return e, false
    end
    e = { first = frame, last = frame, calls = 1, details = details, minClearance = clearance }
    list[#list + 1] = e
    return e, true
end
function M.ledger.flush(episodes, reports)
    return M.ledger.due(episodes, reports, math.huge)
end
-- The run-end line: the four ledger counters of `values` (missing = 0), in LEDGER_KEYS order.
function M.ledgerLine(values)
    local parts = {}
    for _, name in ipairs(M.LEDGER_KEYS) do
        parts[#parts + 1] = name .. "=" .. tostring((values or {})[name] or 0)
    end
    return table.concat(parts, " ")
end
function M.ledger.due(episodes, reports, now)
    local out = {}
    for key, list in pairs(episodes) do
        for i = #list, 1, -1 do
            local episode = list[i]
            if now - episode.last > MATCH_FRAMES then
                local matched = false
                for _, frame in ipairs(reports[key] or {}) do
                    if
                        frame >= episode.first - MATCH_FRAMES
                        and frame <= episode.last + MATCH_FRAMES
                    then
                        matched = true
                        break
                    end
                end
                episode.key, episode.matched = key, matched
                out[#out + 1] = episode
                table.remove(list, i)
            end
        end
        if #list == 0 then
            episodes[key] = nil
        end
    end
    for key, frames in pairs(reports) do
        for i = #frames, 1, -1 do
            if now - frames[i] > 3 * MATCH_FRAMES then
                table.remove(frames, i)
            end
        end
        if #frames == 0 then
            reports[key] = nil
        end
    end
    return out
end

-- Host: decide a report. entry: { pos = {[frame] = {x, y, speed, touch}}, last, size, inScope };
-- player: {[frame] = {x, y, seq}}; size: player size; now: host logic frame; exists: the enemy
-- still exists. Returns accepted, reason, best clearance, frames since last seen, gone.
function M.decide(report, entry, player, size, now, exists)
    if not entry then
        return false, 1, -1, -1, false
    end
    local frames = now - entry.last
    local gone = not exists
    if not entry.inScope then
        return false, 5, -1, frames, gone
    end
    if gone and frames > EXPIRE_FRAMES then
        return false, 2, -1, frames, gone
    end
    local consumed
    for frame = now - HISTORY, now do
        local p = player[frame]
        if p and p.seq >= report.seq then
            consumed = frame
            break
        end
    end
    consumed = consumed or now
    local centre = gone and math.min(consumed, entry.last) or consumed
    local best, bestTouch, near = nil, nil, false
    for frame = centre - WINDOW, centre + WINDOW do
        local p, e = player[frame], entry.pos[frame]
        if p and e then
            local dx, dy = p.x - e.x, p.y - e.y
            local clearance = math.sqrt(dx * dx + dy * dy) - (size + entry.size)
            if clearance <= BOUND + SPEED_FRAMES * (e.speed or 0) then
                near = true
                if e.touch then
                    bestTouch = bestTouch and math.min(bestTouch, clearance) or clearance
                end
            end
            best = best and math.min(best, clearance) or clearance
        end
    end
    if not near then
        return false, 3, best or -1, frames, gone
    end
    if not bestTouch then
        return false, 10, best, frames, gone
    end
    return true, 0, bestTouch, frames, gone
end

-- Shared ------------------------------------------------------------------------------------
local cached, cachedTime = nil, -1
local function info()
    local now = Isaac.GetTime()
    if now ~= cachedTime then
        local ok, value = pcall(native.api_info)
        cached, cachedTime = ok and type(value) == "table" and value or nil, now
    end
    return cached
end
local function identityOf(e)
    local data = e:GetData()
    local id = type(data) == "table" and rawget(data, "__isaac_lan_replica")
    if type(id) == "number" then
        return id -- a replica on the guest
    end
    local ok, value = pcall(native.combat_identity, e:GetSprite())
    return ok and type(value) == "number" and value or nil
end
local function describe(e)
    local npc = e:ToNPC()
    local ok, boss = pcall(function()
        return npc and npc:IsBoss()
    end)
    return {
        npc = npc ~= nil,
        boss = ok and boss or false,
        type = e.Type,
        friendly = e:HasEntityFlags(EntityFlag.FLAG_FRIENDLY)
            or e:HasEntityFlags(EntityFlag.FLAG_CHARM),
        damage = e.CollisionDamage,
        dead = e:IsDead() or e.HitPoints <= 0,
    }
end
local hurt = _IsaacLanModules and _IsaacLanModules["netfix/hurt_feedback"] or {}
local reports, verdicts, touches = {}, {}, {}
local function drain()
    if netfix.dispatch then
        netfix.dispatch()
    end
end
if netfix.on then
    netfix.on(KIND, function(slot, bytes)
        reports[#reports + 1] = { slot = slot, bytes = bytes }
    end)
    netfix.on(VERDICT_KIND, function(slot, bytes)
        verdicts[#verdicts + 1] = { slot = slot, bytes = bytes }
    end)
    netfix.on(TOUCH_KIND, function(_, bytes)
        touches[#touches + 1] = bytes
    end)
end

-- Guest -------------------------------------------------------------------------------------
local blockedUntil = 0
local touchable = {} -- enemy id -> false while the host says it does not touch players
local function takeTouches()
    for _, bytes in ipairs(touches) do
        local changes = M.decodeTouch(bytes)
        if changes then
            M.applyTouch(touchable, changes)
            count("touch_received")
        else
            count("touch_malformed")
        end
    end
    touches = {}
end
local function ownPlayer(slot)
    local ok, heads = pcall(native.rooms_heads)
    local index = ok and type(heads) == "table" and heads[tostring(slot)]
    return index and Isaac.GetPlayer(index) or nil
end
local function takeVerdicts(now)
    drain()
    for _, message in ipairs(verdicts) do
        local verdict = M.decodeVerdict(message.bytes)
        if verdict then
            count(verdict.accepted and "verdict_accepted" or "verdict_rejected")
            trace(
                "verdict_received",
                -1,
                verdict.id,
                verdict.accepted and 1 or 0,
                verdict.reason,
                -1,
                0
            )
            if hurt.verdict then
                hurt.verdict(verdict.id, verdict.accepted, verdict.outcome, now, verdict.reason)
            end
        else
            count("verdict_malformed")
        end
    end
    verdicts = {}
end
local function guestFrame(state)
    if not netfix.effective("victim_contact") then
        return
    end
    local me = ownPlayer(state.slot)
    if not me then
        return
    end
    local now = Isaac.GetTime()
    takeVerdicts(now)
    takeTouches()
    if hurt.frame then
        hurt.frame(now, VERDICT_TIMEOUT_MS)
    end
    local cooldown = me:GetDamageCooldown()
    local present = {}
    for _, e in ipairs(Isaac.GetRoomEntities()) do
        if e.Type >= 10 and e.Type ~= 1000 then
            local data = e:GetData()
            local id = type(data) == "table" and rawget(data, "__isaac_lan_replica")
            if type(id) == "number" then
                present[id] = true
            end
            if type(id) == "number" and M.inScope(describe(e)) then
                local clearance = me.Position:Distance(e.Position) - (me.Size + e.Size)
                if
                    clearance < 0
                    and touchable[id] == false
                    and now >= blockedUntil
                    and cooldown == 0
                then
                    count("skipped_untouchable")
                elseif M.shouldReport(clearance, cooldown, now, blockedUntil, touchable[id]) then
                    blockedUntil = now + COOLDOWN_MS
                    local report = {
                        id = id,
                        seq = netfix.sampled(),
                        px = me.Position.X,
                        py = me.Position.Y,
                        ex = e.Position.X,
                        ey = e.Position.Y,
                        ms = now,
                    }
                    local ok, why = netfix.send(0, KIND, M.encode(report), true)
                    count(ok and "sent" or ("send_" .. tostring(why)))
                    trace(
                        "report_sent",
                        state.slot,
                        id,
                        report.seq,
                        report.px,
                        report.py,
                        report.ex,
                        report.ey,
                        clearance
                    )
                    if ok and hurt.start then
                        hurt.start(id, state.slot, me, now)
                    end
                end
            end
        end
    end
    -- Touch state lives as long as the replica: a later room or a new enemy starts touchable.
    for id in pairs(touchable) do
        if not present[id] then
            touchable[id] = nil
        end
    end
end

-- Host --------------------------------------------------------------------------------------
local registry, players, pending = {}, {}, {}
local lastNative = {} -- slot -> enemy id -> { amount, flags, countdown, frame } (cancelled calls)
local announce = {} -- touch changes to send this logic frame: { {id, touch}, ... }
local episodes, reportFrames = {}, {} -- the lost-damage ledger, keyed M.key(slot, id)
local ledgerRun, ledgerHost = {}, false -- this run's ledger counters; the host role was active
local function countLedger(name)
    count(name)
    ledgerRun[name] = (ledgerRun[name] or 0) + 1
end
local capable, capableFrame = {}, -1
local settling = false -- our own re-application is in progress (not cancelled)
local function frameCount()
    return Game():GetFrameCount()
end
local function hostState()
    local state = info()
    return state and state.active == 1 and state.authority == 1 and state or nil
end
local function refresh(state)
    local frame = frameCount()
    if capableFrame == frame then
        return
    end
    capableFrame = frame
    for slot = 1, 7 do
        capable[slot] = slot < (state.players or 0) and netfix.effective("victim_contact", slot)
            or false
    end
end
local function anyCapable()
    for slot = 1, 7 do
        if capable[slot] then
            return true
        end
    end
    return false
end
local function slotOf(player)
    local ok, value = pcall(native.player_owner, player)
    return ok and type(value) == "number" and value - 1 or -1
end
local function sendVerdict(slot, id, accepted, reason, outcome)
    local ok, why =
        netfix.send(slot, VERDICT_KIND, M.encodeVerdict(id, accepted, reason, outcome), true)
    count(ok and "verdict_sent" or ("verdict_send_" .. tostring(why)))
end
local function takeReports(state)
    drain()
    for _, message in ipairs(reports) do
        local report = M.decode(message.bytes)
        if report then
            count("received")
            local list = pending[message.slot] or {}
            pending[message.slot] = list
            report.at = frameCount()
            list[#list + 1] = report
            local key = M.key(message.slot, report.id)
            local frames = reportFrames[key] or {}
            reportFrames[key] = frames
            frames[#frames + 1] = report.at
            trace(
                "report_received",
                message.slot,
                report.id,
                report.seq,
                report.px,
                report.py,
                report.ex,
                report.ey
            )
        else
            count("malformed")
        end
    end
    reports = {}
    -- Reports whose sender has no player for 30 logic frames are answered "no player".
    local now = frameCount()
    for slot, list in pairs(pending) do
        for i = #list, 1, -1 do
            if now - list[i].at > 30 then
                local report = table.remove(list, i)
                count("rejected_no_player")
                sendVerdict(slot, report.id, false, 8, 0)
            end
        end
    end
end
local function applyReports(player, slot)
    local list = pending[slot]
    if not list or #list == 0 then
        return
    end
    pending[slot] = {}
    local now = frameCount()
    for _, report in ipairs(list) do
        local entry = registry[report.id]
        local e = entry and entry.ptr.Ref
        local exists = e ~= nil and e:Exists()
        local accepted, reason, distance, frames, gone
        if not capable[slot] then
            accepted, reason, distance, frames, gone = false, 7, -1, -1, not exists
        else
            accepted, reason, distance, frames, gone =
                M.decide(report, entry, players[slot] or {}, player.Size, now, exists)
        end
        trace(
            "report_verdict",
            slot,
            report.id,
            accepted and 1 or 0,
            reason,
            distance,
            frames,
            BOUND,
            gone and 1 or 0
        )
        if accepted then
            -- The native call's own values when one was cancelled for this enemy lately.
            local seen = (lastNative[slot] or {})[report.id]
            local fresh = seen and now - seen.frame <= HISTORY
            local amount = fresh and seen.amount or entry.damage
            local flags = fresh and seen.flags or PROBE.defaultFlags
            local countdown = fresh and seen.countdown or PROBE.defaultCountdown
            local before = player:GetDamageCooldown()
            settling = true
            local ok, returned = pcall(function()
                return player:TakeDamage(
                    amount,
                    flags,
                    exists and EntityRef(e) or EntityRef(nil),
                    countdown
                )
            end)
            settling = false
            returned = ok and returned
            count(returned and "applied" or "applied_no_damage")
            trace(
                "damage_detail",
                slot,
                report.id,
                returned and 1 or 0,
                before,
                player:GetDamageCooldown(),
                -1,
                -1,
                countdown,
                exists and 1 or 0
            )
            sendVerdict(slot, report.id, true, 0, returned and 1 or 2)
        else
            count("rejected_" .. (REASONS[reason] or tostring(reason)))
            sendVerdict(slot, report.id, false, reason, 0)
        end
    end
end

-- Ledger: count and trace settled episodes; at a run end, settle the open ones and log the line.
local function settle(list)
    for _, episode in ipairs(list) do
        local d = episode.details
        countLedger(episode.matched and "cancel_matched" or "cancel_unmatched")
        trace(
            "contact_episode",
            d.slot,
            d.id,
            episode.matched and 1 or 0,
            d.type,
            d.variant,
            episode.minClearance or d.clearance,
            episode.calls,
            episode.last - episode.first + 1,
            d.clearance
        )
    end
end
-- Logs "LEDGER reason=<why> cancel_episodes=.. cancel_matched=.. cancel_unmatched=..
-- native_kept_no_id=.." once per run on a host (also used by the lab at the end of a scenario).
function M.finishLedger(reason)
    if not ledgerHost then
        return nil
    end
    settle(M.ledger.flush(episodes, reportFrames))
    local line = M.ledgerLine(ledgerRun)
    log("LEDGER reason=" .. tostring(reason) .. " " .. line)
    episodes, reportFrames, ledgerRun, ledgerHost = {}, {}, {}, false
    return line
end

-- Callbacks ---------------------------------------------------------------------------------
Isaac.AddCallback(owner, ModCallbacks.MC_POST_GAME_END, function()
    guarded("ledger", M.finishLedger, "game_end")
end)
Isaac.AddCallback(owner, ModCallbacks.MC_PRE_GAME_EXIT, function()
    guarded("ledger", M.finishLedger, "game_exit")
end)
Isaac.AddCallback(owner, ModCallbacks.MC_POST_RENDER, function()
    guarded("render", function()
        local state = info()
        if state and state.active == 1 and state.authority ~= 1 and state.ready == 1 then
            guestFrame(state)
        end
    end)
end)
Isaac.AddCallback(owner, ModCallbacks.MC_POST_UPDATE, function()
    guarded("update", function()
        local state = hostState()
        if not state then
            return
        end
        refresh(state)
        takeReports(state)
        ledgerHost = true
        local now = frameCount()
        if #announce > 0 then
            for _, bytes in ipairs(M.encodeTouch(announce)) do
                for slot = 1, 7 do
                    if capable[slot] then
                        local ok, why = netfix.send(slot, TOUCH_KIND, bytes, true)
                        count(ok and "touch_sent" or ("touch_send_" .. tostring(why)))
                    end
                end
            end
            announce = {}
        end
        settle(M.ledger.due(episodes, reportFrames, now))
        for id, entry in pairs(registry) do
            if now - entry.last > HISTORY then
                registry[id] = nil
            end
        end
    end)
end)
Isaac.AddCallback(owner, ModCallbacks.MC_NPC_UPDATE, function(_, npc)
    guarded("npc", function()
        local state = hostState()
        if not state then
            return
        end
        refresh(state)
        if not anyCapable() then
            return
        end
        local id = identityOf(npc)
        if not id then
            return
        end
        local now = frameCount()
        local entry = registry[id]
        if not entry then
            entry = { ptr = EntityPtr(npc), pos = {} }
            registry[id] = entry
        end
        entry.inScope = M.inScope(describe(npc))
        local touch = PROBE.touchingClasses[npc.EntityCollisionClass] == true
        -- The guest assumes touchable until told otherwise; announce every change.
        if entry.inScope and touch ~= (entry.announced ~= false) then
            entry.announced = touch
            announce[#announce + 1] = { id, touch }
            count(touch and "touch_announced_on" or "touch_announced_off")
        end
        entry.last, entry.size, entry.damage = now, npc.Size, npc.CollisionDamage
        entry.pos[now] = {
            x = npc.Position.X,
            y = npc.Position.Y,
            speed = npc.Velocity:Length(),
            touch = touch,
        }
        entry.pos[now - HISTORY] = nil
    end)
end)
Isaac.AddCallback(owner, ModCallbacks.MC_POST_PEFFECT_UPDATE, function(_, player)
    guarded("player", function()
        local state = hostState()
        if not state then
            return
        end
        refresh(state)
        takeReports(state)
        local slot = slotOf(player)
        if slot < 1 or not capable[slot] then
            return
        end
        local now = frameCount()
        local history = players[slot] or {}
        players[slot] = history
        history[now] =
            { x = player.Position.X, y = player.Position.Y, seq = netfix.sequence(slot) or 0 }
        history[now - HISTORY] = nil
        applyReports(player, slot)
    end)
end)
-- The native contact damage of an in-scope enemy on a capable guest's player is cancelled (false);
-- the collision itself (pushing) is not touched. Our own re-application passes (settling).
Isaac.AddCallback(
    owner,
    ModCallbacks.MC_ENTITY_TAKE_DMG,
    function(_, entity, amount, flags, source, countdown)
        if settling then
            return nil
        end
        local cancel = false
        guarded("damage", function()
            local player = entity and entity:ToPlayer()
            if not player or not hostState() then
                return
            end
            local slot = slotOf(player)
            if slot < 1 or not capable[slot] then
                return
            end
            local src = source and source.Entity
            if not src or not M.isContact(flags, source.Type) or not M.inScope(describe(src)) then
                return
            end
            local id = identityOf(src)
            if not id then
                -- The guest could not report an enemy without an identity: keep it native.
                countLedger("native_kept_no_id")
                return
            end
            local frame = frameCount()
            local seen = lastNative[slot] or {}
            lastNative[slot] = seen
            seen[id] = { amount = amount, flags = flags, countdown = countdown, frame = frame }
            local clearance = player.Position:Distance(src.Position) - (player.Size + src.Size)
            local _, opened = M.ledger.cancelled(episodes, M.key(slot, id), frame, {
                slot = slot,
                id = id,
                type = src.Type,
                variant = src.Variant,
                clearance = clearance,
            })
            if opened then
                countLedger("cancel_episodes")
            end
            cancel = true
            count("native_cancelled")
        end)
        if cancel then
            return false
        end
    end,
    EntityType.ENTITY_PLAYER
)
log("LOADED kind=" .. KIND)
return M
