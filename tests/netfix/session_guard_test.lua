-- Offline test of src/netfix/lua/session_guard.lua (switch session_guard) with stubbed natives and
-- a fake clock: canStart (seam S107) and the host-left watch on the poll.
-- Usage: lua5.3 session_guard_test.lua <directory of src/netfix/lua>
local directory = assert(arg[1], "directory of the netfix Lua modules")

local failures = 0
local function expect(condition, what)
    if not condition then
        failures = failures + 1
        io.stderr:write("FAIL " .. what .. "\n")
    end
end
local function equal(actual, expected, what)
    expect(actual == expected, what .. ": " .. tostring(actual) .. " ~= " .. tostring(expected))
end

local PHASES = {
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

-- A world: the clock, input readiness, what the natives were asked, the poll status.
local world
local function load(switches)
    world = {
        time = 1000,
        ready = true,
        -- input_virtual makes input ready when this is true
        reenableWorks = false,
        virtual = 0,
        fails = {},
        leaves = 0,
        leaveResult = true,
        status = { phase = 0, hosting = 0 },
        previous = { phase = 0, hosting = 0 },
        polls = 0,
        log = {},
    }
    _G._NetfixSessionGuard = nil
    _G.Isaac = {
        DebugString = function(line)
            world.log[#world.log + 1] = line
        end,
        GetTime = function()
            return world.time
        end,
    }
    _G._IsaacLanStatus = function()
        return world.previous
    end
    _G._IsaacLan = {
        net_phases = function()
            return PHASES
        end,
        input_ready = function()
            return world.ready
        end,
        input_virtual = function()
            world.virtual = world.virtual + 1
            if world.reenableWorks then
                world.ready = true
            end
            return true
        end,
        net_fail = function(message)
            world.fails[#world.fails + 1] = message
            return false
        end,
        net_leave = function()
            world.leaves = world.leaves + 1
            return world.leaveResult
        end,
        net_poll = function()
            world.polls = world.polls + 1
            local status = {}
            for key, value in pairs(world.status) do
                status[key] = value
            end
            return status
        end,
        netfix = {
            enabled = function(name)
                return switches[name] == true
            end,
        },
    }
    return assert(loadfile(directory .. "/session_guard.lua"))()
end

-- One frame of upstream's _IsaacLanFrame: poll, then the status gets `prepared` (main.lua).
local function frame(prepared)
    local status = _G._IsaacLan.net_poll("fp")
    status.prepared = prepared
    world.previous = status
    return status
end

-- canStart: input ready at once.
do
    local M = load({ session_guard = true })
    local guard = rawget(_G, "_NetfixSessionGuard")
    expect(guard == M, "switch on: the global is the module")
    expect(guard.canStart(_G._IsaacLan) == true, "ready at once")
    equal(world.virtual, 0, "nothing re-enabled")
    equal(#world.fails, 0, "nothing failed")
end

-- canStart: input off (a late Online Play request), back after one re-enable.
do
    local M = load({ session_guard = true })
    world.ready, world.reenableWorks = false, true
    expect(M.canStart(_G._IsaacLan) == true, "recovers after one re-enable")
    equal(world.virtual, 1, "re-enabled once")
    equal(#world.fails, 0, "no failure")
    local text = table.concat(world.log, "\n")
    expect(text:find("NETFIX_GUARD input_not_ready", 1, true) ~= nil, "logged the refusal")
    expect(text:find("NETFIX_GUARD input_virtual reenabled=true", 1, true) ~= nil, "logged it")
    expect(text:find("NETFIX_GUARD input_ready", 1, true) ~= nil, "logged the recovery")
    -- A later start of another run begins afresh (one re-enable again).
    world.time = world.time + 60000
    world.ready, world.reenableWorks = false, true
    expect(M.canStart(_G._IsaacLan) == true, "a later start recovers too")
    equal(world.virtual, 2, "its own re-enable")
end

-- canStart: input stays off: refused, re-enabled once, net_fail once after about 2 s.
do
    local M = load({ session_guard = true })
    M.now = function()
        return world.time
    end
    world.ready = false
    local calls, refusals = 0, 0
    for _ = 1, 150 do -- 150 frames at 16 ms: 2.4 s
        calls = calls + 1
        if not M.canStart(_G._IsaacLan) then
            refusals = refusals + 1
        end
        if world.time - 1000 < M.GIVE_UP_MS - 16 then
            equal(#world.fails, 0, "not before 2 s (t=" .. world.time .. ")")
        end
        world.time = world.time + 16
    end
    equal(refusals, calls, "never ready")
    equal(world.virtual, 1, "re-enabled once only")
    equal(#world.fails, 1, "net_fail exactly once")
    equal(world.fails[1], M.REASON, "with the stable reason")
    equal(M.REASON, "virtual input unavailable", "the reason netfix/ui words")
    local text = table.concat(world.log, "\n")
    expect(text:find("NETFIX_GUARD gave_up after_ms=", 1, true) ~= nil, "logged giving up")
    -- The session failed: the next poll says so and the start state resets; a new session's
    -- start, input fine, starts.
    world.status = { phase = PHASES.failed, hosting = 0, error = "x" }
    frame(false)
    world.ready = true
    expect(M.canStart(_G._IsaacLan) == true, "a new session starts")
    equal(#world.fails, 1, "still one failure")
end

-- canStart: the state also resets when canStart was not asked for a while (no poll wrap needed).
do
    local M = load({ session_guard = true })
    world.ready = false
    M.canStart(_G._IsaacLan)
    world.time = world.time + 500
    M.canStart(_G._IsaacLan)
    world.time = world.time + 30000
    M.canStart(_G._IsaacLan)
    equal(#world.fails, 0, "a pause between two starts is not a long refusal")
    equal(world.virtual, 2, "each start re-enables once")
end

-- canStart never throws, even when a native does.
do
    local M = load({ session_guard = true })
    _G._IsaacLan.input_virtual = function()
        error("boom")
    end
    world.ready = false
    local ok, result = pcall(M.canStart, _G._IsaacLan)
    expect(ok and result == false, "a throwing input_virtual: refused, no throw")
    _G._IsaacLan.input_ready = function()
        error("boom")
    end
    ok, result = pcall(M.canStart, _G._IsaacLan)
    expect(ok and result == false, "a throwing input_ready: refused, no throw")
end

-- Host left while this guest is on the death screen: net_leave once after about 1 s.
do
    load({ session_guard = true })
    world.status = { phase = PHASES.running, hosting = 0 }
    for _ = 1, 10 do
        frame(true)
        world.time = world.time + 16
    end
    equal(world.leaves, 0, "running fine: nothing")
    world.status = { phase = PHASES.failed, hosting = 0, error = "Steam 房主已离开" }
    local start = world.time
    while world.time - start < 3000 do
        frame(true) -- the death screen: the run stays prepared
        if world.time - start < 1000 - 16 then
            equal(world.leaves, 0, "not before 1 s (" .. (world.time - start) .. " ms)")
        end
        world.time = world.time + 16
    end
    equal(world.leaves, 1, "net_leave exactly once")
    local text = table.concat(world.log, "\n")
    expect(text:find("NETFIX_GUARD host_left_leave", 1, true) ~= nil, "logged the leave")
    -- Back in the menu (no longer prepared), then a later session failing on another death screen
    -- leaves again.
    world.status = { phase = PHASES.idle, hosting = 0 }
    frame(false)
    frame(false)
    world.status = { phase = PHASES.closed, hosting = 0 }
    for _ = 1, 100 do
        frame(true)
        world.time = world.time + 16
    end
    equal(world.leaves, 2, "closed counts as ended too")
end

-- Never on the host; never while upstream recovers the guest; never when the run is not prepared.
do
    load({ session_guard = true })
    world.status = { phase = PHASES.failed, hosting = 1, error = "x" }
    for _ = 1, 200 do
        frame(true)
        world.time = world.time + 16
    end
    equal(world.leaves, 0, "never on the host")
    world.status = { phase = PHASES.failed, hosting = 0, recovering = true, error = "x" }
    for _ = 1, 200 do
        frame(true)
        world.time = world.time + 16
    end
    equal(world.leaves, 0, "never while recovering")
    world.status = { phase = PHASES.failed, hosting = 0, error = "x" }
    for _ = 1, 200 do
        frame(false)
        world.time = world.time + 16
    end
    equal(world.leaves, 0, "never when the run is not prepared (upstream left it)")
    world.status = { phase = PHASES.lobby, hosting = 0 }
    for _ = 1, 200 do
        frame(true)
        world.time = world.time + 16
    end
    equal(world.leaves, 0, "never in a live session")
end

-- The pure watch: the 1 s and the reset.
do
    local M = load({ session_guard = true })
    local state = {}
    expect(not M.leaveStep(state, PHASES, PHASES.failed, 0, true, false, 0), "starts")
    expect(not M.leaveStep(state, PHASES, PHASES.failed, 0, true, false, 999), "under 1 s")
    expect(M.leaveStep(state, PHASES, PHASES.failed, 0, true, false, 1000), "1 s: leave")
    expect(not M.leaveStep(state, PHASES, PHASES.failed, 0, true, false, 5000), "only once")
    expect(not M.leaveStep(state, PHASES, PHASES.running, 0, true, false, 6000), "reset")
    expect(not M.leaveStep(state, PHASES, PHASES.failed, 0, true, false, 7000), "again")
    expect(M.leaveStep(state, PHASES, PHASES.failed, 0, true, false, 8000), "again: leave")
end

-- The poll wrap is chain-safe: it calls what was there and returns its status unchanged.
do
    load({ session_guard = true })
    world.status = { phase = PHASES.lobby, hosting = 0, players = 2 }
    local status = frame(false)
    expect(status.phase == PHASES.lobby and status.players == 2, "status passed through")
    equal(world.polls, 1, "the original poll ran once")
end

-- Switch off: no global, no wrap.
do
    local original
    load({})
    original = _G._IsaacLan.net_poll
    expect(rawget(_G, "_NetfixSessionGuard") == nil, "switch off: no global")
    local M = assert(loadfile(directory .. "/session_guard.lua"))()
    expect(_G._IsaacLan.net_poll == original, "switch off: net_poll untouched")
    expect(M.canStart == nil, "switch off: no canStart")
    expect(#world.log == 0, "switch off: nothing logged")
end

if failures > 0 then
    io.stderr:write(failures .. " failure(s)\n")
    os.exit(1)
end
print("session_guard_test: OK")
