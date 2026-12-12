-- netfix experiment `victim_hits` v0 (outer docs/DESIGN_FEEL.md section 2.12): hostile projectiles
-- only. The guest decides "was I hit" on its own screen and reports it on the netfix channel; for
-- that guest's player the host ignores the native projectile collision and, after a plausibility
-- check, applies the damage natively with the projectile as the source.
--
-- Embedded through netfix/build.cmake (seam S28) as module "netfix/victim_hits"; it runs at bridge
-- load after upstream's modules. With the switch off it registers nothing and returns an empty
-- table. Everything else stays host-decided (contact damage, lasers, explosions, hazards,
-- projectiles with any ProjectileFlags, guests without the capability, player-owned projectiles).
--
-- v2 (outer DESIGN_FEEL 2.13, step 1): the guest hides its replica of a projectile at the frame it
-- reports the contact, the host answers every report with a verdict (kind 0x21), and the guest
-- shows the replica again on a rejection or when no verdict came within VERDICT_TIMEOUT_MS.
--
-- v3 (DESIGN_FEEL 2.13, step 2): the verdict also says whether the damage was taken, and the guest
-- starts its own hurt presentation at the report (module netfix/hurt_feedback). A rejected
-- projectile goes back to the host's native collision for that player, so a rejected report never
-- leaves the guest unhittable by it. Lab only (refused outside the isolated lab profile): the
-- global _NetfixLabKnobs = { reject_every = N, delay_every = M, delay_ms = D } makes the host reject
-- every Nth report (reason 9) and hold every Mth verdict back by D ms.
--
-- v4 (round 10): the host tells each capable guest which hostile projectiles are out of scope
-- (ProjectileFlags != 0, kind 0x22, as soon as it sees them, and when a projectile's flags turn
-- non-zero later); the guest's view has no ProjectileFlags. The guest neither reports, hides nor
-- presents a hurt for those, so their native hit arrives with the host's view as without the switch.
-- Out of scope is sticky on both ends for the projectile's life. A contact before the announcement
-- arrives still falls back to the v3 path (rejected "out of scope", hurt presentation waits for the
-- native hit).
local native = _IsaacLan
local netfix = native and native.netfix
local M = { counters = {}, rejected = {} }
if not (netfix and netfix.enabled and netfix.enabled("victim_hits")) then
    return M
end

local KIND = 0x20 -- net/netfix/kinds.h victim_hit_report, reliable lane
local VERDICT_KIND = 0x21 -- victim_hit_verdict, host -> guest, reliable lane
local SCOPE_KIND = 0x22 -- victim_hit_scope, host -> guest, reliable lane
local SCOPE_FORMAT = ">d" -- one host identity; a message holds 1..SCOPE_MAX of them
local SCOPE_MAX = 64
-- id (host identity), accepted (1/0), reason (0 = accepted, see REASONS), outcome (0 not applied,
-- 1 damage taken, 2 accepted without damage: absorbed or already invincible)
local VERDICT_FORMAT = ">dBBB"
-- How long a hidden replica waits for its verdict before it is shown again (ms of the guest's
-- clock). The verdict normally arrives one round trip plus at most one host logic frame after the
-- report: report -> damage applied measured 33-101 ms (p95, one-way 20-60 ms, DESIGN_FEEL 2.12),
-- plus the way back. 500 ms covers that at round trips up to ~300 ms with room for one reliable
-- resend. It is longer than upstream's window for unconfirmed hits (0.35 s,
-- presentation/event_ledger.lua) because a replica shown again and then accepted reappears for the
-- rest of its life, while a verdict that is merely late costs nothing visible.
local VERDICT_TIMEOUT_MS = 500
-- id (host identity), newest sampled input sequence, drawn player x y, drawn projectile x y,
-- the guest's local time in ms
local FORMAT = ">dI4ffffd"
-- A projectile that stopped existing (hit a wall, another player, was removed) keeps its record
-- this many logic frames: a report for it is checked on the stored positions and, if plausible,
-- applied with the stored damage and no source entity.
local EXPIRE_FRAMES = 8
local BOUND = 40 -- units: largest host-side clearance accepted around the reported input
local WINDOW = 3 -- logic frames either side of the frame that consumed the reported input
local HISTORY = 45 -- logic frames of positions kept per projectile and per player
-- Verdict reasons (netfix/README.md): 0 accepted, 1 unknown projectile, 2 expired (gone for more
-- than EXPIRE_FRAMES), 3 too far, 4 already resolved, 5 out of scope (stays native), 6 retired
-- (v0: gone; v0.1 checks gone projectiles instead), 7 the sender's capability is not effective,
-- 8 no player for the sender, 9 forced (lab knob reject_every)
local REASONS = {
    "unknown",
    "expired",
    "too_far",
    "duplicate",
    "out_of_scope",
    "gone",
    "not_effective",
    "no_player",
    "forced",
}
local owner = { Name = "Seamless Coop / victim_hits" }
local trace = netfix.trace or function() end

local function count(name)
    M.counters[name] = (M.counters[name] or 0) + 1
end
local function log(text)
    Isaac.DebugString("LAN_NETWORK NETFIX_VICTIM " .. text)
end
local function guarded(name, fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then
        count("error_" .. name)
        if (M.counters["error_" .. name] or 0) <= 5 then
            log("ERROR " .. name .. " " .. tostring(err))
        end
    end
    return ok and err
end
-- native.api_info at most once per millisecond (collision callbacks ask many times per update).
-- Not keyed on Isaac.GetFrameCount(): it does not advance on a guest, whose game updates are
-- replaced by the replica.
local cached, cachedFrame = nil, -1
local function info()
    local frame = Isaac.GetTime()
    if frame ~= cachedFrame then
        local ok, value = pcall(native.api_info)
        cached, cachedFrame = ok and type(value) == "table" and value or nil, frame
    end
    return cached
end
local function clearance(a, b)
    return a.Position:Distance(b.Position) - (a.Size + b.Size)
end

-- Hostile: an enemy projectile, not friendly or charmed, not spawned by a player or a familiar
-- (the guest's view has no ProjectileFlags: upstream's own guest-side test, lanbot/observe.lua).
local function hostile(e)
    if e.Type ~= EntityType.ENTITY_PROJECTILE then
        return false
    end
    if e:HasEntityFlags(EntityFlag.FLAG_FRIENDLY) or e:HasEntityFlags(EntityFlag.FLAG_CHARM) then
        return false
    end
    local spawner = e.SpawnerType
    return spawner ~= EntityType.ENTITY_PLAYER and spawner ~= EntityType.ENTITY_FAMILIAR
end

-- Reports arrive through the channel's per-kind delivery (netfix/channel.lua); the host handles
-- them in the reporting player's own update.
local reports = {}
local function drain()
    if netfix.dispatch then
        netfix.dispatch()
    end
end
local verdicts, scopes = {}, {}
if netfix.on then
    netfix.on(SCOPE_KIND, function(_, bytes)
        scopes[#scopes + 1] = bytes
    end)
    netfix.on(KIND, function(slot, bytes)
        reports[#reports + 1] = { slot = slot, bytes = bytes }
    end)
    netfix.on(VERDICT_KIND, function(slot, bytes)
        verdicts[#verdicts + 1] = { slot = slot, bytes = bytes }
    end)
end

-- Pure codec and decision logic (tests/netfix/victim_hits_test.lua).
function M.encode(report)
    return string.pack(
        FORMAT,
        report.id,
        report.seq,
        report.px,
        report.py,
        report.sx,
        report.sy,
        report.ms
    )
end
function M.decode(bytes)
    if type(bytes) ~= "string" or #bytes ~= string.packsize(FORMAT) then
        return nil
    end
    local id, seq, px, py, sx, sy, ms = string.unpack(FORMAT, bytes)
    return { id = id, seq = seq, px = px, py = py, sx = sx, sy = sy, ms = ms }
end
-- entry: the host's record of the projectile (or nil); player: { [frame] = {x, y, seq} };
-- size: player size + projectile size; now: the host's logic frame.
-- exists: the projectile entity still exists on the host.
-- Returns accepted, reason (0 = accepted), distance (host clearance used), frames since last seen,
-- gone (accepted on the stored record of a projectile that no longer exists).
function M.decide(report, entry, player, size, now, exists)
    if not entry then
        return false, 1, -1, -1, false
    end
    local frames = now - entry.last
    local gone = not exists
    if entry.resolved then
        return false, 4, -1, frames, gone
    end
    if not entry.inScope then
        return false, 5, -1, frames, gone
    end
    if gone and frames > EXPIRE_FRAMES then
        return false, 2, -1, frames, gone
    end
    -- The host frame that consumed the reported input: the first with a sequence >= it.
    local consumed
    for frame = now - HISTORY, now do
        local p = player[frame]
        if p and p.seq >= report.seq then
            consumed = frame
            break
        end
    end
    consumed = consumed or now
    -- A gone projectile has no positions after its last frame: check around the earlier of the
    -- consuming frame and its last frame (where it ended, e.g. on another player).
    local centre = gone and math.min(consumed, entry.last) or consumed
    local best
    for frame = centre - WINDOW, centre + WINDOW do
        local p, s = player[frame], entry.pos[frame]
        if p and s then
            local dx, dy = p.x - s.x, p.y - s.y
            local distance = math.sqrt(dx * dx + dy * dy) - size
            best = best and math.min(best, distance) or distance
        end
    end
    if not best or best > BOUND then
        return false, 3, best or -1, frames, gone
    end
    return true, 0, best, frames, gone
end
function M.encodeVerdict(id, accepted, reason, outcome)
    return string.pack(VERDICT_FORMAT, id, accepted and 1 or 0, reason, outcome or 0)
end
function M.decodeVerdict(bytes)
    if type(bytes) ~= "string" or #bytes ~= string.packsize(VERDICT_FORMAT) then
        return nil
    end
    local id, accepted, reason, outcome = string.unpack(VERDICT_FORMAT, bytes)
    return { id = id, accepted = accepted == 1, reason = reason, outcome = outcome }
end
-- What a hidden replica does now: "keep" (verdict pending or accepted), "show" (rejected: a wrong
-- hide), "timeout" (no verdict in time).
function M.hideState(entry, now)
    if entry.verdict == false then
        return "show"
    end
    if entry.verdict == nil and now - entry.at > VERDICT_TIMEOUT_MS then
        return "timeout"
    end
    return "keep"
end
M.BOUND, M.REASONS, M.EXPIRE_FRAMES = BOUND, REASONS, EXPIRE_FRAMES
-- Scope announcements (v4): ids -> list of messages of at most SCOPE_MAX ids each.
function M.encodeScope(ids)
    local messages, parts = {}, {}
    for _, id in ipairs(ids) do
        parts[#parts + 1] = string.pack(SCOPE_FORMAT, id)
        if #parts == SCOPE_MAX then
            messages[#messages + 1] = table.concat(parts)
            parts = {}
        end
    end
    if #parts > 0 then
        messages[#messages + 1] = table.concat(parts)
    end
    return messages
end
function M.decodeScope(bytes)
    local size = string.packsize(SCOPE_FORMAT)
    if
        type(bytes) ~= "string"
        or #bytes == 0
        or #bytes % size ~= 0
        or #bytes > size * SCOPE_MAX
    then
        return nil
    end
    local ids = {}
    for offset = 1, #bytes, size do
        ids[#ids + 1] = string.unpack(SCOPE_FORMAT, bytes, offset)
    end
    return ids
end
M.VERDICT_TIMEOUT_MS = VERDICT_TIMEOUT_MS

-- Lab knobs (DESIGN_FEEL 2.13 forced rejections): which report gets rejected or a late verdict.
-- knobs: { reject_every, delay_every, delay_ms }; n: the host's report count (1-based).
function M.forced(knobs, n)
    if type(knobs) ~= "table" then
        return false, 0
    end
    local reject = (knobs.reject_every or 0) > 0 and n % knobs.reject_every == 0
    local delay = (knobs.delay_every or 0) > 0 and n % knobs.delay_every == 0
    return reject, delay and (knobs.delay_ms or 800) or 0
end

-- Guest -------------------------------------------------------------------------------------
local hurt = _IsaacLanModules and _IsaacLanModules["netfix/hurt_feedback"] or {}
local reported = {} -- host identity -> local time of the report
local outOfScope = {} -- host identity -> local time the host announced it out of scope (v4)
local skipped = {} -- out-of-scope contacts not reported: host identity -> local time
local function takeScopes(now)
    for _, bytes in ipairs(scopes) do
        local ids = M.decodeScope(bytes)
        if ids then
            for _, id in ipairs(ids) do
                outOfScope[id] = now
            end
            count("scope_received")
        else
            count("scope_malformed")
        end
    end
    scopes = {}
end
-- Replicas hidden at their report: id -> { ptr, at (ms), visible (before hiding), frame (render
-- frame of the report), slot, verdict (nil pending / true / false), shown, notDrawn }
local hidden = {}
local renderFrame = 0
-- A view apply writes the host's Visible back onto every replica (sync/entity_schema.lua lists
-- it), so a hidden replica is hidden again right after each committed view, before the frame is
-- drawn.
local function rehide()
    for _, entry in pairs(hidden) do
        if not entry.shown then
            local e = entry.ptr.Ref
            if e and e:Exists() then
                e.Visible = false
            end
        end
    end
end
-- Called once by the bridge after each committed view; neither detector wraps the other.
function M.viewCommitted()
    if next(hidden) then
        guarded("rehide", rehide)
    end
end
local function show(id, entry, reason, now)
    entry.shown = true
    local e = entry.ptr.Ref
    if e and e:Exists() then
        e.Visible = entry.visible
    end
    count(reason == 1 and "shown_rejected" or "shown_timeout")
    trace("hit_shown", entry.slot, id, reason, now - entry.at)
end
local function takeVerdicts(now)
    drain()
    for _, message in ipairs(verdicts) do
        local verdict = M.decodeVerdict(message.bytes)
        if verdict then
            local entry = hidden[verdict.id]
            trace(
                "verdict_received",
                entry and entry.slot or -1,
                verdict.id,
                verdict.accepted and 1 or 0,
                verdict.reason,
                entry and now - entry.at or -1,
                entry and entry.shown and 1 or 0
            )
            count(verdict.accepted and "verdict_accepted" or "verdict_rejected")
            if hurt.verdict then
                hurt.verdict(verdict.id, verdict.accepted, verdict.outcome, now, verdict.reason)
            end
            if entry then
                if entry.shown and verdict.accepted then
                    count("accepted_after_timeout")
                end
                entry.verdict = verdict.accepted
            end
        else
            count("verdict_malformed")
        end
    end
    verdicts = {}
end
local function updateHidden(now)
    for id, entry in pairs(hidden) do
        if not entry.shown then
            local state = M.hideState(entry, now)
            if state ~= "keep" then
                show(id, entry, state == "show" and 1 or 2, now)
            elseif not entry.notDrawn and renderFrame > entry.frame then
                -- The first frame after the report's frame: drawn without this replica (hidden,
                -- or already removed by the view).
                local e = entry.ptr.Ref
                entry.notDrawn = true
                trace(
                    "hit_not_drawn",
                    entry.slot,
                    id,
                    now - entry.at,
                    (e and e:Exists()) and (e.Visible and 2 or 0) or 1
                )
            end
        end
        if now - entry.at > 10000 then
            hidden[id] = nil
        end
    end
end
local function ownPlayer(slot)
    local ok, heads = pcall(native.rooms_heads)
    local index = ok and type(heads) == "table" and heads[tostring(slot)]
    return index and Isaac.GetPlayer(index) or nil
end
local function guestFrame(state)
    if not netfix.effective("victim_hits") then
        return
    end
    local me = ownPlayer(state.slot)
    if not me then
        return
    end
    local now = Isaac.GetTime()
    renderFrame = renderFrame + 1
    takeVerdicts(now)
    takeScopes(now)
    updateHidden(now)
    if hurt.frame then
        hurt.frame(now, VERDICT_TIMEOUT_MS)
    end
    for _, e in ipairs(Isaac.FindByType(EntityType.ENTITY_PROJECTILE)) do
        local data = e:GetData()
        local id = type(data) == "table" and rawget(data, "__isaac_lan_replica")
        if type(id) == "number" and not reported[id] and hostile(e) then
            local gap = clearance(me, e)
            if gap < 0 and outOfScope[id] then
                -- Decided natively on the host; its hit arrives with the view.
                if not skipped[id] then
                    skipped[id] = now
                    count("scope_skipped")
                    trace("scope_skip", state.slot, id, gap)
                end
            elseif gap < 0 then
                reported[id] = now
                local report = {
                    id = id,
                    seq = netfix.sampled(),
                    px = me.Position.X,
                    py = me.Position.Y,
                    sx = e.Position.X,
                    sy = e.Position.Y,
                    ms = now,
                }
                local ok, reason = netfix.send(0, KIND, M.encode(report), true)
                count(ok and "sent" or ("send_" .. tostring(reason)))
                if ok then
                    -- Local hit feedback, step 1: the replica is not drawn from the next frame on.
                    hidden[id] = {
                        ptr = EntityPtr(e),
                        at = now,
                        visible = e.Visible,
                        frame = renderFrame,
                        slot = state.slot,
                    }
                    e.Visible = false
                    trace("hit_hidden", state.slot, id, renderFrame)
                    -- Local hit feedback, step 2: the hurt presentation starts now.
                    if hurt.start then
                        hurt.start(id, state.slot, me, now)
                    end
                end
                trace(
                    "report_sent",
                    state.slot,
                    id,
                    report.seq,
                    report.px,
                    report.py,
                    report.sx,
                    report.sy,
                    gap
                )
            end
        end
    end
    for _, list in ipairs({ reported, outOfScope, skipped }) do
        for id, at in pairs(list) do
            if now - at > 10000 then
                list[id] = nil
            end
        end
    end
end

-- Host --------------------------------------------------------------------------------------
local registry, players, pending = {}, {}, {}
-- v4: out-of-scope projectiles to announce this frame (ids), and those already out (by pointer
-- hash, for the collision callbacks; sticky for the projectile's life).
local announce, outByHash = {}, {}
local capable, capableFrame = {}, -1
local function frameCount()
    return Game():GetFrameCount()
end
local function refresh(state)
    local frame = frameCount()
    if capableFrame == frame then
        return
    end
    capableFrame = frame
    for slot = 1, 7 do
        capable[slot] = slot < (state.players or 0) and netfix.effective("victim_hits", slot)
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
local function hostState()
    local state = info()
    return state and state.active == 1 and state.authority == 1 and state or nil
end
-- Lab knobs, read when used and honoured only in the isolated lab profile (native.netfix.lab()).
local reportCount, labRefused = 0, false
local function knobs()
    local value = rawget(_G, "_NetfixLabKnobs")
    if type(value) ~= "table" then
        return nil
    end
    if not (netfix.lab and netfix.lab()) then
        if not labRefused then
            labRefused = true
            log("lab knobs refused: not the isolated lab profile")
        end
        return nil
    end
    return value
end
local delayed = {} -- verdicts held back by the delay knob: { at (ms), slot, bytes }
local function sendVerdict(slot, id, accepted, reason, outcome, delayMs)
    local bytes = M.encodeVerdict(id, accepted, reason, outcome)
    if delayMs and delayMs > 0 then
        delayed[#delayed + 1] = { at = Isaac.GetTime() + delayMs, slot = slot, bytes = bytes }
        count("verdict_delayed")
        return
    end
    local ok, why = netfix.send(slot, VERDICT_KIND, bytes, true)
    count(ok and "verdict_sent" or ("verdict_send_" .. tostring(why)))
end
local function sendDelayed()
    local now = Isaac.GetTime()
    for i = #delayed, 1, -1 do
        local item = delayed[i]
        if now >= item.at then
            table.remove(delayed, i)
            local ok, why = netfix.send(item.slot, VERDICT_KIND, item.bytes, true)
            count(ok and "verdict_sent" or ("verdict_send_" .. tostring(why)))
        end
    end
end
-- Projectiles whose report was rejected go back to the native collision for that player.
local native_again = {}
local function takeReports(state)
    drain()
    for _, message in ipairs(reports) do
        local report = M.decode(message.bytes)
        if report then
            report.slot, report.received = message.slot, frameCount()
            trace(
                "report_received",
                message.slot,
                report.id,
                report.seq,
                report.px,
                report.py,
                report.sx,
                report.sy
            )
            pending[message.slot] = pending[message.slot] or {}
            table.insert(pending[message.slot], report)
            count("received")
        else
            count("malformed")
        end
    end
    reports = {}
    -- A report whose sender has no player in any updated room is rejected after a while.
    for slot, list in pairs(pending) do
        for i = #list, 1, -1 do
            if frameCount() - list[i].received > 30 then
                local report = table.remove(list, i)
                count("rejected_no_player")
                trace("report_verdict", slot, report.id, 0, 8, -1, -1, BOUND)
                sendVerdict(slot, report.id, false, 8, 0)
                log(
                    string.format(
                        "reject id=%s slot=%d reason=no_player",
                        tostring(report.id),
                        slot
                    )
                )
            end
        end
    end
    refresh(state)
end
-- Hearts the player has (half hearts: red + soul, black included in soul); nil when unreadable.
local function hearts(player)
    local ok, value = pcall(function()
        return player:GetHearts() + player:GetSoulHearts()
    end)
    return ok and value or -1
end
local function cooldown(player)
    local ok, value = pcall(function()
        return player:GetDamageCooldown()
    end)
    return ok and value or -1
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
        local size = player.Size + (exists and e.Size or entry and entry.size or 0)
        local accepted, reason, distance, frames, gone
        reportCount = reportCount + 1
        local forceReject, delayMs = M.forced(knobs(), reportCount)
        if not capable[slot] then
            accepted, reason, distance, frames, gone = false, 7, -1, -1, not exists
        else
            accepted, reason, distance, frames, gone =
                M.decide(report, entry, players[slot] or {}, size, now, exists)
            if accepted and forceReject then
                accepted, reason = false, 9
            end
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
            count(gone and "accepted_gone" or "accepted")
            entry.resolved = true
            -- Native damage: invincibility frames, damage modifiers, flags and on-hit effects stay
            -- the engine's. A gone projectile cannot be the source: no source entity then.
            local amount = exists and M.amount(e) or entry.amount or 1
            local before, heartsBefore = cooldown(player), hearts(player)
            local source = exists and EntityRef(e) or EntityRef(nil)
            local returned = player:TakeDamage(amount, 0, source, M.COUNTDOWN)
            local x, y =
                exists and e.Position.X or entry.x or 0, exists and e.Position.Y or entry.y or 0
            trace(
                "damage_applied",
                slot,
                report.id,
                amount,
                0,
                player.Position.X,
                player.Position.Y,
                x,
                y,
                gone and 1 or 0
            )
            trace(
                "damage_detail",
                slot,
                report.id,
                returned and 1 or 0,
                before,
                cooldown(player),
                heartsBefore,
                hearts(player),
                M.COUNTDOWN,
                exists and 1 or 0
            )
            sendVerdict(slot, report.id, true, 0, returned and 1 or 2, delayMs)
            if exists then
                e:Die()
            end
        else
            sendVerdict(slot, report.id, false, reason, 0, delayMs)
            if exists then
                -- Decided natively from now on: a rejected report must not leave the guest
                -- unhittable by this projectile.
                native_again[GetPtrHash(e)] = { slot = slot, frame = now }
                count("native_again")
            end
            local name = REASONS[reason] or tostring(reason)
            count("rejected_" .. name)
            log(
                string.format(
                    "reject id=%s slot=%d reason=%s distance=%.1f frames=%d gone=%s",
                    tostring(report.id),
                    slot,
                    name,
                    distance,
                    frames,
                    tostring(gone)
                )
            )
        end
    end
end
-- What a native projectile hit passes to the player's damage (measured in the lab, F with the
-- switch off: amount = the projectile's CollisionDamage, flags 0, countdown 30).
M.COUNTDOWN = 30
function M.amount(projectile)
    local amount = projectile.CollisionDamage
    return type(amount) == "number" and amount > 0 and amount or 1
end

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
        takeReports(state)
        sendDelayed()
        local now = frameCount()
        if #announce > 0 then
            for _, bytes in ipairs(M.encodeScope(announce)) do
                for slot = 1, 7 do
                    if capable[slot] then
                        local ok, why = netfix.send(slot, SCOPE_KIND, bytes, true)
                        count(ok and "scope_sent" or ("scope_send_" .. tostring(why)))
                    end
                end
            end
            announce = {}
        end
        for hash, frame in pairs(outByHash) do
            if now - frame > HISTORY then
                outByHash[hash] = nil
            end
        end
        for hash, item in pairs(native_again) do
            if now - item.frame > HISTORY then
                native_again[hash] = nil
            end
        end
        for id, entry in pairs(registry) do
            if now - entry.last > HISTORY then
                registry[id] = nil
            end
        end
    end)
end)
Isaac.AddCallback(owner, ModCallbacks.MC_POST_PROJECTILE_UPDATE, function(_, projectile)
    guarded("projectile", function()
        local state = hostState()
        if not state then
            return
        end
        refresh(state)
        if not anyCapable() or not hostile(projectile) then
            return
        end
        local ok, id = pcall(native.combat_identity, projectile:GetSprite())
        if not ok or type(id) ~= "number" then
            return
        end
        local now = frameCount()
        local entry = registry[id]
        local flagless = projectile.ProjectileFlags == 0
        if not entry then
            entry = { ptr = EntityPtr(projectile), pos = {}, inScope = true }
            registry[id] = entry
        end
        if entry.inScope and not flagless then
            -- Out of scope from now on (sticky): tell the capable guests.
            entry.inScope = false
            announce[#announce + 1] = id
            count("scope_announced")
        end
        if not entry.inScope then
            outByHash[GetPtrHash(projectile)] = now
        end
        entry.last, entry.size = now, projectile.Size
        entry.amount, entry.x, entry.y =
            M.amount(projectile), projectile.Position.X, projectile.Position.Y
        entry.pos[now] = { x = projectile.Position.X, y = projectile.Position.Y }
        entry.pos[now - HISTORY] = nil
    end)
end)
Isaac.AddCallback(owner, ModCallbacks.MC_POST_PEFFECT_UPDATE, function(_, player)
    guarded("player", function()
        local state = hostState()
        if not state then
            return
        end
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
-- The native collision between an in-scope hostile projectile and a capable guest's player copy
-- decides nothing: neither damage nor the projectile's death (true = ignore the collision).
local function ignored(projectile, player)
    if not (projectile and player) or not hostile(projectile) then
        return false
    end
    local p = projectile:ToProjectile()
    if not p or p.ProjectileFlags ~= 0 or outByHash[GetPtrHash(projectile)] then
        return false
    end
    local slot = slotOf(player)
    local again = native_again[GetPtrHash(projectile)]
    if again and again.slot == slot then
        return false
    end
    return slot >= 1 and capable[slot] == true
end
Isaac.AddCallback(owner, ModCallbacks.MC_PRE_PROJECTILE_COLLISION, function(_, projectile, collider)
    local player = collider and collider:ToPlayer()
    if player and hostState() and ignored(projectile, player) then
        count("collisions_ignored")
        return true
    end
end)
Isaac.AddCallback(owner, ModCallbacks.MC_PRE_PLAYER_COLLISION, function(_, player, collider)
    local projectile = collider and collider:ToProjectile()
    if projectile and hostState() and ignored(projectile, player) then
        count("collisions_ignored")
        return true
    end
end)
log("LOADED kind=" .. KIND)
return M
