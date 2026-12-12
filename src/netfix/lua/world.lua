-- netfix switch `world`, Lua side of the instanced world (src/netfix/world/world.h). Embedded as
-- module "netfix/world"; global _NetfixWorld with the switch on.
--
-- A mode provides the blueprint of its challenge (M.provide). On the host this module keeps that
-- blueprint set (native.netfix.world_blueprint) while the host's session is in the lobby or a run
-- of that challenge, and sends it to every guest that lists `world` (kind 0x83 world_blueprint,
-- reliable lane) once per guest link and blueprint. A guest sets what it receives, so its own
-- floors - the first one of a run included - are built from the same blueprint instead of its own
-- random generator; the guest drops it when its session ends. Without the message (an older host,
-- a lost race) the guest's own floor is cut down to the host's rooms by world_retain (seam S134).
--
--   M.provide(challenge, fn)  fn() -> rooms, start (world_blueprint's arguments); nil fn drops it
--   M.minimap(hidden)         the local "native minimap hidden" display flag (world_minimap)
--   M.hudPersonal(on)         the local "own HUD only" display flag (world_hud_personal)
--   M.encode(rooms, start) -> bytes, M.decode(bytes) -> rooms, start | nil (none) | false (bad)
--   M.observe(status)         one poll with upstream's net_poll status (installed by M.install)
--   M.receive(slot, bytes)    a world_blueprint message (installed by M.install)
-- Everything goes through M.install(deps) so the offline test (tests/netfix/world_test.lua) can
-- drive it: deps.native (world_blueprint, world_minimap, world_hud_personal), deps.netfix (send,
-- effective), deps.phases (net_phases), deps.log.
local M = {}

M.KIND = 0x83 -- net/netfix/kinds.h world_blueprint: host -> guest, reliable
M.FORMAT = 1 -- first byte of a message
local MAX_ROOMS = 64 -- core/netfix/world.h maxRooms
local SEATS = ((rawget(_G, "_IsaacLan") or {}).max_players or 10) - 1
local ROOM = ">BBBBI4I4" -- anchor, shape, stage, type, variant, seed (12 bytes)

-- Wire: format (1), start (1, 0 = none), count (1), then count rooms of ROOM.
function M.encode(rooms, start)
    if rooms == nil then
        return string.pack(">BBB", M.FORMAT, 0, 0)
    end
    assert(#rooms >= 1 and #rooms <= MAX_ROOMS, "world.encode: 1..64 rooms")
    local parts = { string.pack(">BBB", M.FORMAT, start or 1, #rooms) }
    for _, room in ipairs(rooms) do
        parts[#parts + 1] =
            string.pack(ROOM, room[1], room[2], room[3], room[4], room[5], room[6] or 0)
    end
    return table.concat(parts)
end

function M.decode(bytes)
    if type(bytes) ~= "string" or #bytes < 3 then
        return false
    end
    local format, start, count = string.unpack(">BBB", bytes)
    if format ~= M.FORMAT or count > MAX_ROOMS or #bytes ~= 3 + count * 12 then
        return false
    end
    if count == 0 then
        if start ~= 0 then
            return false
        end
        return nil
    end
    if start < 1 or start > count then
        return false
    end
    local rooms, at = {}, 4
    for i = 1, count do
        local index, shape, stage, kind, variant, seed
        index, shape, stage, kind, variant, seed, at = string.unpack(ROOM, bytes, at)
        rooms[i] = { index, shape, stage, kind, variant, seed }
    end
    return rooms, start
end

local deps
local providers = {}
local current = nil -- host: the encoded blueprint set here; nil when none
local sent = {} -- host: sent[seat] = the bytes that guest has
local remote = false -- guest: the blueprint set here came from the host

local function log(text)
    if deps and deps.log then
        deps.log("LAN_NETWORK NETFIX_WORLD " .. text)
    end
end

function M.provide(challenge, fn)
    providers[challenge] = fn
end

function M.minimap(hidden)
    local set = deps and deps.native.world_minimap
    return set ~= nil and set(hidden == true) == true
end

-- UI1: the local "own HUD only" display flag (world_hud_personal): no team panels while on.
function M.hudPersonal(on)
    local set = deps and deps.native.world_hud_personal
    return set ~= nil and set(on == true) == true
end

-- Phases in which a session holds a blueprint: the lobby and everything of a run.
local function holding(phase)
    local p = deps.phases
    return phase == p.lobby
        or phase == p.loading
        or phase == p.running
        or phase == p.waiting
        or phase == p.finishing
        or phase == p.returning
end

local function setNative(rooms, start)
    if rooms == nil then
        return deps.native.world_blueprint() == true
    end
    local ok, why = deps.native.world_blueprint(rooms, start)
    if not ok then
        log("blueprint refused " .. tostring(why))
    end
    return ok == true
end

local function host(status)
    local fn = holding(status.phase) and providers[status.challenge]
    local bytes, rooms, start = nil, nil, nil
    if fn then
        rooms, start = fn()
        bytes = rooms and M.encode(rooms, start) or nil
    end
    if bytes ~= current then
        if bytes and not setNative(rooms, start) then
            bytes = nil
        end
        if not bytes and current then
            setNative(nil)
        end
        log(
            (bytes and "set" or "cleared")
                .. " challenge="
                .. tostring(status.challenge)
                .. " rooms="
                .. tostring(rooms and #rooms or 0)
        )
        current = bytes
    end
    local none = M.encode(nil)
    for seat = 1, SEATS do
        local linked = ((status.connected or 0) >> seat) & 1 == 1
            and deps.netfix.effective("world", seat) == true
        local want = current or (sent[seat] and none) or nil
        if not linked then
            sent[seat] = nil
        elseif want and sent[seat] ~= want then
            if deps.netfix.send(seat, M.KIND, want, true) == true then
                sent[seat] = want ~= none and want or nil
                log("sent seat=" .. seat .. " bytes=" .. #want)
            end
        end
    end
end

function M.observe(status)
    if type(status) ~= "table" or not deps then
        return
    end
    if status.hosting == 1 then
        if remote then
            remote = false
            setNative(nil)
        end
        host(status)
        return
    end
    if current then -- no longer hosting
        current, sent = nil, {}
        setNative(nil)
        log("cleared (not hosting)")
    end
    if remote and not holding(status.phase) then
        remote = false
        setNative(nil)
        log("guest cleared (session ended)")
    end
end

function M.receive(slot, bytes)
    if not deps or slot ~= 0 then
        return
    end
    local rooms, start = M.decode(bytes)
    if rooms == false then
        log("guest bad message bytes=" .. #tostring(bytes))
        return
    end
    if rooms == nil then
        remote = false
        setNative(nil)
        log("guest cleared by the host")
        return
    end
    remote = setNative(rooms, start)
    log("guest set rooms=" .. #rooms .. " start=" .. start .. " ok=" .. tostring(remote))
end

function M.install(d)
    deps = assert(d, "netfix.world deps")
    current, sent, remote = nil, {}, false
    return M
end

-- Wiring (the game) ----------------------------------------------------------------------------

local native = rawget(_G, "_IsaacLan")
local netfix = native and native.netfix
if
    netfix
    and type(netfix.enabled) == "function"
    and netfix.enabled("world")
    and netfix.world_blueprint
then
    M.install({
        native = netfix,
        netfix = netfix,
        phases = native.net_phases(),
        log = function(text)
            Isaac.DebugString(text)
        end,
    })
    if type(netfix.on) == "function" then
        netfix.on(M.KIND, M.receive)
    end
    -- Every frame, menus included (upstream's _IsaacLanFrame polls through native.net_poll): a
    -- guest's messages are dispatched here too, so a blueprint sent in the lobby is set before the
    -- run's first floor is generated.
    local poll = native.net_poll
    native.net_poll = function(...)
        local status = poll(...)
        if type(netfix.dispatch) == "function" then
            pcall(netfix.dispatch)
        end
        local ok, err = pcall(M.observe, status)
        if not ok then
            Isaac.DebugString("LAN_NETWORK NETFIX_WORLD error " .. tostring(err))
        end
        return status
    end
    _G._NetfixWorld = M
end

return M
