-- Offline test of src/netfix/lua/world.lua (the instanced world's Lua side, W2): the wire format,
-- the host keeping a mode's blueprint set while its session plays that challenge and sending it to
-- every linked guest that lists `world` (again after a reconnect, "none" when it is dropped), the
-- guest setting what it receives and dropping it when its session ends.
-- Usage: lua5.3 world_test.lua <directory of src/netfix/lua>
local directory = assert(arg[1], "directory of the netfix Lua modules")

local failures, count = 0, 0
local function expect(condition, what)
    count = count + 1
    if not condition then
        failures = failures + 1
        io.stderr:write("FAIL " .. what .. "\n")
    end
end
local function equal(a, b, what)
    expect(a == b, what .. ": " .. tostring(a) .. " ~= " .. tostring(b))
end

-- Loaded without a native table: nothing is wired, the pure parts work.
_G._IsaacLan = nil
local W = assert(loadfile(directory .. "/world.lua"))()
expect(rawget(_G, "_NetfixWorld") == nil, "no native table: no global")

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
local ROOMS = {
    { 168, 1, 1, 1, 2, 77 },
    { 0, 8, 4, 1, 1078, 1001 },
    { 117, 6, 4, 1, 391, 4294967295 },
}

-- Wire format.
do
    local bytes = W.encode(ROOMS, 1)
    equal(#bytes, 3 + 3 * 12, "encoded size")
    local rooms, start = W.decode(bytes)
    equal(start, 1, "start")
    equal(#rooms, 3, "rooms")
    for i, room in ipairs(ROOMS) do
        for k = 1, 6 do
            equal(rooms[i][k], room[k], "room " .. i .. " field " .. k)
        end
    end
    local none = W.encode(nil)
    expect(W.decode(none) == nil, "none decodes to nil")
    expect(W.decode(bytes:sub(1, -2)) == false, "truncated")
    expect(W.decode("\2" .. bytes:sub(2)) == false, "unknown format")
    expect(W.decode(string.pack(">BBB", 1, 4, 3) .. bytes:sub(4)) == false, "start out of range")
    expect(W.decode(string.pack(">BBB", 1, 1, 0)) == false, "none with a start")
    expect(W.decode(nil) == false and W.decode("") == false, "empty")
end

-- One fake end: native world_blueprint / world_minimap / world_hud_personal, the channel's send / effective.
local function fake()
    local f = { set = {}, sent = {}, effective = {}, logs = {}, refuse = false }
    f.native = {
        world_blueprint = function(rooms, start)
            if rooms == nil then
                f.set[#f.set + 1] = "clear"
                f.blueprint = nil
                return true
            end
            if f.refuse then
                return false, "refused"
            end
            f.set[#f.set + 1] = #rooms .. "@" .. start
            f.blueprint = rooms
            return true
        end,
        world_minimap = function(hidden)
            f.minimap = hidden
            return hidden
        end,
        world_hud_personal = function(on)
            f.personal = on
            return on
        end,
    }
    f.netfix = {
        effective = function(name, seat)
            return name == "world" and f.effective[seat] == true
        end,
        send = function(seat, kind, bytes, reliable)
            f.sent[#f.sent + 1] = { seat = seat, kind = kind, bytes = bytes, reliable = reliable }
            return true
        end,
    }
    local w = assert(loadfile(directory .. "/world.lua"))()
    w.install({
        native = f.native,
        netfix = f.netfix,
        phases = PHASES,
        log = function(text)
            f.logs[#f.logs + 1] = text
        end,
    })
    f.w = w
    return f
end

local function status(phase, challenge, connected, hosting)
    return {
        phase = PHASES[phase],
        challenge = challenge,
        connected = connected,
        hosting = hosting == false and 0 or 1,
    }
end

-- Host: the provider's blueprint is set in the lobby and sent to each linked guest once.
do
    local f = fake()
    local calls = 0
    f.w.provide(1900, function()
        calls = calls + 1
        return ROOMS, 1
    end)
    f.w.observe(status("lobby", 0, 0x7))
    equal(#f.set, 0, "another challenge: nothing set")
    f.effective[1] = true
    f.w.observe(status("lobby", 1900, 0x7))
    equal(f.set[1], "3@1", "set in the lobby")
    equal(#f.sent, 1, "sent to the one guest that lists world")
    equal(f.sent[1].seat, 1, "seat 1")
    equal(f.sent[1].kind, 0x83, "kind world_blueprint")
    expect(f.sent[1].reliable == true, "reliable lane")
    equal(select(2, W.decode(f.sent[1].bytes)), 1, "the message carries the blueprint")
    f.w.observe(status("running", 1900, 0x7))
    equal(#f.set, 1, "set once")
    equal(#f.sent, 1, "sent once")
    -- Seat 2's link comes up: it gets it too.
    f.effective[2] = true
    f.w.observe(status("running", 1900, 0x7))
    equal(#f.sent, 2, "a new guest link gets it")
    equal(f.sent[2].seat, 2, "seat 2")
    -- Seat 1 leaves and comes back: sent again.
    f.w.observe(status("running", 1900, 0x5))
    f.w.observe(status("running", 1900, 0x7))
    equal(#f.sent, 3, "a reconnected guest gets it again")
    equal(f.sent[3].seat, 1, "seat 1 again")
    -- The lobby of the next match keeps it (no new message).
    f.w.observe(status("returning", 1900, 0x7))
    f.w.observe(status("lobby", 1900, 0x7))
    equal(#f.sent, 3, "kept through the return to the lobby")
    -- Another challenge selected: cleared here, "none" to both guests.
    f.w.observe(status("lobby", 0, 0x7))
    equal(f.set[#f.set], "clear", "cleared for another challenge")
    equal(#f.sent, 5, "none sent to the guests that had it")
    expect(W.decode(f.sent[4].bytes) == nil and W.decode(f.sent[5].bytes) == nil, "none")
    f.w.observe(status("lobby", 0, 0x7))
    equal(#f.sent, 5, "none only once")
    -- The session ends: nothing held.
    f.w.observe(status("lobby", 1900, 0x7))
    equal(f.set[#f.set], "3@1", "set again")
    f.w.observe(status("idle", 1900, 0, true))
    equal(f.set[#f.set], "clear", "cleared when the session ends")
    expect(calls > 0, "provider asked")
end

-- Host: a refused blueprint is not sent; a guest without the capability gets nothing.
do
    local f = fake()
    f.refuse = true
    f.w.provide(1900, function()
        return ROOMS, 1
    end)
    f.w.observe(status("lobby", 1900, 0x3))
    equal(#f.sent, 0, "nothing sent without the capability")
    f.effective[1] = true
    f.w.observe(status("lobby", 1900, 0x3))
    equal(#f.sent, 0, "a refused blueprint is not sent")
    local refused = 0
    for _, line in ipairs(f.logs) do
        if line:find("blueprint refused", 1, true) then
            refused = refused + 1
        end
    end
    expect(refused >= 1, "refusal logged")
end

-- Guest: sets the host's blueprint, clears it on "none" and when its session ends; only slot 0
-- counts; a host role drops what it got as a guest.
do
    local f = fake()
    f.w.receive(1, W.encode(ROOMS, 2))
    equal(#f.set, 0, "only the host (slot 0) sends blueprints")
    f.w.receive(0, "junk")
    equal(#f.set, 0, "a bad message changes nothing")
    f.w.receive(0, W.encode(ROOMS, 2))
    equal(f.set[1], "3@2", "guest sets the host's blueprint")
    f.w.observe(status("lobby", 1900, 0x3, false))
    f.w.observe(status("loading", 1900, 0x3, false))
    f.w.observe(status("running", 1900, 0x3, false))
    equal(#f.set, 1, "kept while the session lasts")
    f.w.receive(0, W.encode(nil))
    equal(f.set[2], "clear", "cleared by the host's none")
    f.w.receive(0, W.encode(ROOMS, 1))
    f.w.observe(status("closed", 0, 0, false))
    equal(f.set[#f.set], "clear", "cleared when the guest's session ends")
    local n = #f.set
    f.w.observe(status("idle", 0, 0, false))
    equal(#f.set, n, "cleared once")
    f.w.receive(0, W.encode(ROOMS, 1))
    f.w.observe(status("lobby", 0, 0x1, true))
    equal(f.set[#f.set], "clear", "a guest's blueprint goes when this end hosts")
end

-- The minimap flag.
do
    local f = fake()
    expect(f.w.minimap(true) == true and f.minimap == true, "minimap hidden")
    expect(f.w.minimap(false) == false and f.minimap == false, "minimap shown")
end

-- The own-HUD flag (UI1); a native table without it (Repentance backend) answers false.
do
    local f = fake()
    expect(f.w.hudPersonal(true) == true and f.personal == true, "own HUD only")
    expect(f.w.hudPersonal(false) == false and f.personal == false, "team HUD back")
    expect(f.w.hudPersonal(nil) == false and f.personal == false, "nil is off")
    f.native.world_hud_personal = nil
    expect(f.w.hudPersonal(true) == false, "missing native: false")
end

if failures > 0 then
    io.stderr:write("world_test: " .. failures .. " failure(s)\n")
    os.exit(1)
end
print("world_test: OK (" .. count .. " checks)")
