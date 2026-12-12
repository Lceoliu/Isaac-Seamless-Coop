-- netfix `victim_hits` v3, local hit feedback step 2 (outer docs/DESIGN_FEEL.md 2.13): on the guest,
-- the hurt presentation of its own player starts at the frame it reports a contact instead of one
-- round trip later with the host's view. Embedded as module "netfix/hurt_feedback" (seam S28); it
-- loads before netfix/victim_hits, which drives it. With the switch off it does nothing.
--
-- What it presents, only on the guest's own replica and only for the presentation (hearts stay the
-- host's truth, nothing reaches the simulation):
--   * pose: the body sprite's "Hit" animation, advanced by the local clock; once the host's own
--     "Hit" arrives the later of the two frames is shown, so it never jumps back;
--   * invincibility blinking: the replica's damage cooldown (native.actor_pose), counted down
--     locally from the host's value after a hit (60 = 30 logic frames); while the host's own
--     cooldown runs, the smaller of the two is shown, so the blink never restarts;
--   * no colour flash: the host's view shows none (entity and sprite colour stay white through a
--     hurt, measured in the lab), so there is nothing to start early;
--   * hurt sound: played at once; the same sound arriving later in the host's view is not played
--     again (seam S33 in presentation/audio.lua calls _NetfixSoundFilter).
-- The host's view is applied every frame before this (seam S32 at the end of
-- presentation/motion.lua present() calls _NetfixHurtPresent), so stopping is just "do not
-- override any more". Corrections: rejected, accepted without damage (absorbed, already
-- invincible), or no verdict and no hurt from the host within the timeout -> stop at once.
local native = _IsaacLan
local netfix = native and native.netfix
local F = {}
if not (netfix and netfix.enabled and netfix.enabled("victim_hits")) then
    return F
end

local COOLDOWN = 60 -- the replica's damage cooldown right after a projectile hit (lab, round 8)
local HOLY_MANTLE = CollectibleType and CollectibleType.COLLECTIBLE_HOLY_MANTLE or 313
local HURT_SOUND = SoundEffect and SoundEffect.SOUND_ISAAC_HURT_GRUNT or 55
local SOUND_WINDOW_MS = 1500 -- a host event of the same sound this long after the start is ours
local trace = netfix.trace or function() end
F.counters = {}
local function count(name)
    F.counters[name] = (F.counters[name] or 0) + 1
end

local episode -- the running local presentation, or nil
local hitLength = 10 -- last "Hit" frame; learned from the host's view (max frame seen)
local lastHostCooldown = 0

-- Pure parts (tests/netfix/victim_hits_test.lua).
-- Whether a hit on this replica would be ignored by the engine as the view shows it now.
-- Returns nil (start the presentation) or the cause: 1 invincibility running, 2 Holy Mantle up.
function F.ignoredCause(cooldown, mantle)
    if cooldown and cooldown > 0 then
        return 1
    end
    if mantle then
        return 2
    end
    return nil
end
-- What to show at render frame n of an episode: damage cooldown and "Hit" frame.
-- hostCooldown/hostHit: what the host's view shows this frame (hostHit nil when not in "Hit").
function F.shown(n, hostCooldown, hostStarted, hostHit, length, duration)
    local localCooldown = math.max(0, (duration or COOLDOWN) - n)
    local cooldown = localCooldown
    if hostStarted and hostCooldown > 0 then
        cooldown = math.min(hostCooldown, localCooldown)
    end
    local frame = math.min(n // 2, length)
    local hit = nil
    if n // 2 <= length or hostHit then
        hit = math.max(frame, hostHit or -1)
    end
    return cooldown, hit
end
F.COOLDOWN = COOLDOWN

local function ownPlayer()
    local ok, info = pcall(native.api_info)
    if not ok or type(info) ~= "table" then
        return nil
    end
    local okHeads, heads = pcall(native.rooms_heads)
    local index = okHeads and type(heads) == "table" and heads[tostring(info.slot)]
    return index and Isaac.GetPlayer(index) or nil
end
local function mantleUp(p)
    local ok, has = pcall(function()
        return p:GetEffects():HasCollectibleEffect(HOLY_MANTLE)
    end)
    return ok and has or false
end
-- Writes the damage cooldown into the replica's pose (only replicas accept a pose).
local function setCooldown(p, value)
    local sprite = p:GetSprite()
    local ok, bytes = pcall(native.actor_pose, sprite)
    if not ok or type(bytes) ~= "string" or #bytes < 10 then
        return false
    end
    -- pose: 2 flag bytes, u32 blinkTime, u32 damageCooldown (big-endian, entity_pose.cpp)
    local patched = bytes:sub(1, 6) .. string.pack(">I4", value) .. bytes:sub(11)
    return pcall(native.actor_pose, sprite, patched)
end

local function finish(reason, now)
    local e = episode
    episode = nil
    count("end_" .. reason)
    trace("hurt_local", e.slot, e.id, 2, reason, lastHostCooldown, e.n, now - e.at)
    if reason ~= 1 and now - e.at < 400 then
        pcall(function()
            SFXManager():Stop(HURT_SOUND)
        end)
    end
end

-- The guest reported a contact (victim_hits or victim_contact guest frame). me: its own player.
-- Ids are host identities, one counter for every entity kind (combat_feedback.cpp identify), so a
-- projectile and an enemy never share one. A report while a presentation runs (a projectile and an
-- enemy body in the same frame, or before the local cooldown shows in the view) joins it: one
-- presentation, one sound; each id keeps its own verdict state (pending, damage, corrected).
function F.start(id, slot, me, now, duration)
    if episode then
        episode.ids[id] = episode.ids[id] or "pending"
        count("joined")
        trace("hurt_local", slot, id, 5, 0, lastHostCooldown, episode.n, now - episode.at)
        return true
    end
    local cooldown = me:GetDamageCooldown()
    local cause = F.ignoredCause(cooldown, mantleUp(me))
    if cause then
        count("skip_" .. cause)
        trace("hurt_local", slot, id, 3, cause, cooldown, 0, 0)
        return false
    end
    episode =
        { duration = duration, id = id, ids = { [id] = "pending" }, slot = slot, at = now, n = 0 }
    count("start")
    trace("hurt_local", slot, id, 1, 0, cooldown, 0, 0)
    SFXManager():Play(HURT_SOUND, 1.0, 0, false, 1.0, 0)
    trace("sound", slot, HURT_SOUND, 1, 0, 0)
    return true
end
local function othersStand(e, id)
    for other, state in pairs(e.ids) do
        if other ~= id and (state == "pending" or state == "damage") then
            return true
        end
    end
    return false
end
-- The host's verdict for a report: accepted, outcome (1 damage taken, 2 accepted without damage),
-- reason (5 = out of scope: the host decides it natively).
-- A correction does not stop the presentation when the host's own hurt already started in the
-- view (it is real, from the native collision or another source: the presentation becomes the
-- host's, and the host's sound was already suppressed), nor while another joined report is still
-- pending or took damage. Out of scope: the guest cannot see ProjectileFlags, so its screen contact
-- will most likely land natively; wait for the host's hurt like a missing verdict (F.frame stops it
-- at the timeout when none comes).
function F.verdict(id, accepted, outcome, now, reason)
    local e = episode
    if not e or not e.ids[id] or e.ids[id] == "damage" then
        return -- unknown here, or already known to have taken damage (one verdict per report)
    end
    local correction = not accepted or outcome == 2
    if not correction then
        e.ids[id] = "damage"
        e.verdict = outcome
        return
    end
    if e.hostStarted then
        e.ids[id] = "corrected"
        e.verdict = e.verdict or -1
        count("kept_host_hurt")
        trace("hurt_local", e.slot, id, 4, accepted and 3 or 2, lastHostCooldown, e.n, now - e.at)
        return
    end
    if not accepted and reason == 5 then
        count("wait_native")
        trace("hurt_local", e.slot, id, 4, 6, lastHostCooldown, e.n, now - e.at)
        return
    end
    e.ids[id] = "corrected"
    if othersStand(e, id) then
        count("kept_other_report")
        trace("hurt_local", e.slot, id, 4, 7, lastHostCooldown, e.n, now - e.at)
        return
    end
    if not accepted then
        finish(2, now)
    else
        finish(3, now)
    end
end
-- Every guest frame (MC_POST_RENDER): no verdict and no hurt in the host's view in time -> stop.
function F.frame(now, timeoutMs)
    if
        episode
        and not episode.verdict
        and not episode.hostStarted
        and now - episode.at > timeoutMs
    then
        finish(4, now)
    end
end

-- Seam S32: after the host's view was applied to the actors, before the frame is drawn.
local function present()
    local p = ownPlayer()
    if not p then
        return
    end
    local sprite = p:GetSprite()
    local hostCooldown = p:GetDamageCooldown()
    local hostHit = sprite:GetAnimation() == "Hit" and sprite:GetFrame() or nil
    -- Learn the "Hit" length from the host's own hurts.
    if hostHit and hostHit > hitLength then
        hitLength = hostHit
    end
    lastHostCooldown = hostCooldown
    local e = episode
    if not e then
        return
    end
    local now = Isaac.GetTime()
    if hostCooldown > 0 then
        e.hostStarted = true
    end
    local cooldown, hit = F.shown(e.n, hostCooldown, e.hostStarted, hostHit, hitLength, e.duration)
    if cooldown ~= hostCooldown then
        setCooldown(p, cooldown)
    end
    if hit and (not hostHit or hit > hostHit) then
        sprite:SetFrame("Hit", hit)
    end
    e.n = e.n + 1
    -- Ran its course: the local countdown is over and the host's own cooldown (if it started) too.
    if cooldown == 0 and hostCooldown == 0 and e.n > 2 then
        finish(1, now)
    end
end
-- Seam S33: true = do not play this one-shot sound from the host's view.
local function soundFilter(id)
    local e = episode
    local now = Isaac.GetTime()
    local suppress = id == HURT_SOUND and e ~= nil and now - e.at <= SOUND_WINDOW_MS
    if e then
        trace("sound", e.slot, id, 0, suppress and 1 or 0, now - e.at)
    end
    if suppress then
        count("sound_suppressed")
    end
    return suppress
end
F.present = function()
    local ok, err = pcall(present)
    if not ok then
        count("error_present")
        if (F.counters.error_present or 0) <= 5 then
            Isaac.DebugString("LAN_NETWORK NETFIX_HURT ERROR present " .. tostring(err))
        end
    end
end
F.soundFilter = function(id)
    local ok, result = pcall(soundFilter, id)
    return ok and result or false
end
F.active = function()
    return episode ~= nil
end
_G._NetfixHurtPresent = F.present
_G._NetfixSoundFilter = F.soundFilter
return F
