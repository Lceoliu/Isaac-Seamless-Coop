-- netfix switch `session_guard`, the Lua half (the native half is core/netfix/session_guard.h): a
-- session of ours never hangs silently because something outside it broke this end (outer
-- docs/STEAM_PATH.md 9.2, 8.5).
--
--   1. Start of a run (seam S107, bridge/app/main.lua canStart): upstream starts loading only while
--      native.input_ready() holds. On the owner's machine a late "Online Play" request switched our
--      virtual input off after a Steam join; the guest then never started loading and the host
--      removed it 60 s later ("Player loading timed out") with nothing on either screen. Here, when
--      input is not ready, our virtual input is switched on again once (native.input_virtual) and
--      checked again; if loading still cannot start GIVE_UP_MS after the first refusal, the session
--      is failed once through native.net_fail(REASON), so this end drops out at once with a reason
--      netfix/ui can word ("Game initialization failed: <REASON>"). The state resets when the run
--      starts, when the session is no longer running, or when canStart was not asked for STALE_MS.
--   2. The host left while this guest stays on a run screen that upstream does not leave by itself
--      (the death screen after a game over, an ending: the game's update hook, which leaves a run
--      whose session failed, does not run there): once the session has been failed or closed for
--      LEAVE_AFTER_MS while the run is still prepared, native.net_leave() is called once, which
--      closes the session and takes the game back to the menu. Never on the host, never while
--      upstream is recovering (reconnecting) the guest.
--
-- The status comes from wrapping native.net_poll, as dedicated_host.lua does (chain-safe: the wrap
-- calls whatever was there before; upstream's _IsaacLanFrame looks the native up at each call,
-- tests/netfix/test_netfix_wraps.py). A poll's own status has no `prepared` yet (_IsaacLanFrame adds
-- it after the poll), so it is taken from the previous frame's status (_IsaacLanStatus()).
-- With the switch off this module defines nothing and registers nothing; S107 then calls
-- native.input_ready() as upstream does. Every step logs "LAN_NETWORK NETFIX_GUARD ...".
local native = _IsaacLan
local netfix = native and native.netfix
local M = {}

-- The reason handed to native.net_fail; netfix/ui recognises "Game initialization failed: " .. it.
M.REASON = "virtual input unavailable"
M.GIVE_UP_MS = 2000 -- input still not ready this long after the first refusal: fail the session
M.STALE_MS = 1000 -- canStart not asked for this long: the next call is a new start
M.LEAVE_AFTER_MS = 1000 -- failed or closed this long while the run is prepared: leave it

-- Pure parts (tests/netfix/session_guard_test.lua) -------------------------------------------------

-- The start state: since = first refusal (ms), reenabled = input_virtual was tried, failed =
-- net_fail was called, last = the last call (ms).
function M.newStart()
    return { since = nil, reenabled = false, failed = false, last = nil }
end
local function resetStart(state)
    state.since, state.reenabled, state.failed, state.last = nil, false, false, nil
end
M.resetStart = resetStart

-- One canStart call. natives: input_ready, input_virtual, net_fail (the native table). now: ms.
-- log(line). Returns whether loading may start now.
function M.startStep(state, natives, now, log)
    if state.last and now - state.last > M.STALE_MS then
        resetStart(state)
    end
    state.last = now
    if natives.input_ready() then
        if state.since then
            log(
                string.format(
                    "input_ready after_ms=%d reenabled=%s",
                    now - state.since,
                    tostring(state.reenabled)
                )
            )
        end
        resetStart(state)
        return true
    end
    if state.failed then
        return false
    end
    if not state.since then
        state.since = now
        log("input_not_ready")
    end
    if not state.reenabled then
        state.reenabled = true
        local ok, on = pcall(natives.input_virtual)
        log("input_virtual reenabled=" .. tostring(ok and on))
        if natives.input_ready() then
            log("input_ready after_ms=" .. (now - state.since) .. " reenabled=true")
            resetStart(state)
            return true
        end
    end
    if now - state.since >= M.GIVE_UP_MS then
        state.failed = true
        local ok, needsExit = pcall(natives.net_fail, M.REASON)
        log(
            string.format(
                "gave_up after_ms=%d reason=%s ok=%s needs_exit=%s",
                now - state.since,
                M.REASON,
                tostring(ok),
                tostring(needsExit)
            )
        )
    end
    return false
end

-- One poll of the host-left watch. state: { since, done }. phase, hosting, recovering: this poll's
-- status; prepared: the run is still prepared (the last frame's status). Returns true on the one
-- poll where the guest should leave.
function M.leaveStep(state, phases, phase, hosting, prepared, recovering, now)
    local ended = phase == phases.failed or phase == phases.closed
    if hosting == 1 or recovering or not (ended and prepared) then
        state.since, state.done = nil, false
        return false
    end
    if state.done then
        return false
    end
    state.since = state.since or now
    if now - state.since >= M.LEAVE_AFTER_MS then
        state.done = true
        return true
    end
    return false
end

if not (netfix and type(netfix.enabled) == "function" and netfix.enabled("session_guard")) then
    return M
end

-- Wiring ---------------------------------------------------------------------------------------------

local function log(text)
    Isaac.DebugString("LAN_NETWORK NETFIX_GUARD " .. text)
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
M.now = function()
    return Isaac.GetTime()
end

local start = M.newStart()
local leave = { since = nil, done = false }
local PHASE = type(native.net_phases) == "function" and native.net_phases() or {}

-- Seam S107. Called outside pcall by bridge/runtime/session.lua: never throws.
function M.canStart(natives)
    natives = natives or native
    -- Only a guest gives up: failing the host's session would end the room for everyone, so the host
    -- keeps upstream's wait (after the one re-enable).
    local statusFn = rawget(_G, "_IsaacLanStatus")
    local status = type(statusFn) == "function" and guarded("status", statusFn) or nil
    if type(status) == "table" and status.hosting == 1 then
        natives = {
            input_ready = natives.input_ready,
            input_virtual = natives.input_virtual,
            net_fail = function()
                return false
            end,
        }
    end
    local ok, result = pcall(M.startStep, start, natives, M.now(), log)
    if ok then
        return result == true
    end
    errors = errors + 1
    if errors <= 5 then
        log("ERROR canStart " .. tostring(result))
    end
    local readyOk, ready = pcall(natives.input_ready)
    return readyOk and ready == true
end

local function observe(status, before)
    if type(status) ~= "table" then
        return
    end
    if status.phase ~= PHASE.running and start.since then
        log("start_reset phase=" .. tostring(status.phase))
        resetStart(start)
    end
    local prepared = type(before) == "table" and before.prepared == true
    if
        M.leaveStep(
            leave,
            PHASE,
            status.phase,
            status.hosting,
            prepared,
            status.recovering == true,
            M.now()
        )
    then
        local ok, left = pcall(native.net_leave)
        log(
            string.format(
                "host_left_leave phase=%s error=%s ok=%s left=%s",
                tostring(status.phase),
                tostring(status.error),
                tostring(ok),
                tostring(left)
            )
        )
    end
end

if type(native.net_poll) == "function" and type(native.net_leave) == "function" then
    local poll = native.net_poll
    native.net_poll = function(...)
        local statusFn = rawget(_G, "_IsaacLanStatus")
        local before = type(statusFn) == "function" and guarded("status", statusFn) or nil
        local status = poll(...)
        guarded("observe", observe, status, before)
        return status
    end
else
    log(
        "host_left DISABLED missing="
            .. (type(native.net_poll) ~= "function" and "net_poll" or "net_leave")
    )
end

_G._NetfixSessionGuard = M
log("LOADED")
return M
