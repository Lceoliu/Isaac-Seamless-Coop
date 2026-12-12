-- Isolated native frontend fixture. Drive product commands; never synthesize a session, player or RTT.
local root = RC_TEST_DIR
local role = RC_TEST_SLOT
local n, orig, render = _IsaacLan, _IsaacLanFrame, _IsaacLanMenuRender
local phases = n.net_phases()
local frames, main, opened, chosen, started, dropped = 0, false, false, false, false, false
local function read(name)
    local f = io.open(root .. "/" .. name, "r")
    if f then
        local v = f:read("*l")
        f:close()
        return v
    end
end
local function write(name, v)
    local f = assert(io.open(root .. "/" .. name, "w"))
    f:write(v)
    f:close()
end
local function row(s)
    local f = assert(io.open(root .. "/P" .. role .. ".tsv", "a"))
    f:write(s, "\n")
    f:close()
end
function _IsaacLanMenuRender(a, v, ...)
    if a then
        main = true
    end
    return render(a, v, ...)
end
function _IsaacLanFrame(...)
    local st = orig(...)
    frames = frames + 1
    if not main and not opened and frames > 120 and frames % 65 < 5 then
        n.test_gamepad(4096)
    elseif st.phase == phases.running then
        n.test_gamepad(frames % 90 < 40 and (role % 2 == 0 and 8 or 4) or 0)
    else
        n.test_gamepad(0)
    end
    if frames % 15 ~= 0 then
        return st
    end
    local function step()
        if main and not opened and read("enable-" .. role) then
            if role == 1 then
                _IsaacLanCommand("room_create", "direct")
                opened = true
            else
                local code = read("invite.local")
                if code then
                    _IsaacLanCommand("room_join", "0:" .. code)
                    opened = true
                end
            end
        end
        local code, stats, count, p50, p95 = n.net_roomcode_info()
        if role == 1 and #code == 13 and not read("invite.local") then
            write("invite.local", code)
        end
        if st.phase == phases.lobby and not chosen and st.players >= role then
            _IsaacLanCommand("choose", "0:1")
            chosen = true
        end
        if
            role == 1
            and st.phase == phases.lobby
            and st.players == 4
            and read("start")
            and not started
        then
            _IsaacLanCommand("start", "RANDOM:0:0:0:0:0")
            started = true
        end
        if role == 2 and read("drop") and not dropped then
            n.net_roomcode_lab_drop(1, 1)
            dropped = true
        end
        local gf, room, players, x, y = -1, -1, 0, -1, -1
        if st.phase == phases.running and st.prepared then
            local g = Game()
            gf = g:GetFrameCount()
            room = g:GetRoom():GetFrameCount()
            players = g:GetNumPlayers()
            local p = Isaac.GetPlayer(0)
            x, y = math.floor(p.Position.X), math.floor(p.Position.Y)
        end
        row(table.concat({
            frames,
            Isaac.GetTime(),
            st.phase,
            st.players or 0,
            st.connected or 0,
            st.tick or 0,
            gf,
            room,
            players,
            x,
            y,
            count or 0,
            p50 or -1,
            p95 or -1,
            stats,
            st.prepared and 1 or 0,
            st.runId or "",
            main and 1 or 0,
            chosen and 1 or 0,
        }, "\t"))
    end
    local ok, e = pcall(step)
    if not ok then
        row("ERROR " .. tostring(e))
    end
    return st
end
