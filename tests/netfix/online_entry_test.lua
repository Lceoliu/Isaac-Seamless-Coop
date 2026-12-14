-- Offline test of src/netfix/lua/online_entry.lua:
-- verifies Isaac-native parchment usage (panel/pointer/unstretched paper, zero solid fill rects),
-- steam_ice routing hint toggle, M.sortRooms ordering, intent-first view & modal back() hierarchy,
-- server list add/delete, and prefs language persistence.
-- Usage: lua5.3 online_entry_test.lua <directory of src/netfix/lua> <directory of src/bridge>
local directory = assert(arg[1], "directory of the netfix Lua modules")
local bridge = assert(arg[2], "directory of upstream's bridge modules")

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

local endpoint = assert(loadfile(bridge .. "/core/endpoint.lua"))()

local Key = {
    tab = 9,
    enter = 13,
    left = 37,
    up = 38,
    right = 39,
    down = 40,
    del = 81,
}

local function makeVec(x, y)
    return setmetatable({ X = x or 0, Y = y or 0 }, {
        __add = function(a, b)
            return makeVec(a.X + b.X, a.Y + b.Y)
        end,
    })
end

local function makeEnv(opts)
    opts = opts or {}
    local files = {
        prefs = opts.prefs or "",
        servers = opts.servers or "",
    }
    local commands = {}
    local textOps = {}
    local savedConns = {}
    local sprites = {}
    local panelCalls = {}
    local pointerCalls = {}
    local drawnTexts = {}
    local fillCalls = 0

    _G.Vector = setmetatable({ Zero = makeVec(0, 0) }, {
        __call = function(_, x, y)
            return makeVec(x, y)
        end,
    })
    _G.Color = function(r, g, b, a)
        return { r = r, g = g, b = b, a = a or 1 }
    end
    _G.KColor = function()
        return { isFontColor = true }
    end
    _G.Options = { Language = opts.optionsLang or "zh" }
    _G.Sprite = function()
        local spr = {
            Scale = makeVec(1, 1),
            loaded = nil,
            renders = {},
        }
        function spr:Load(path)
            self.loaded = path
        end
        function spr:SetFrame() end
        function spr:Render(pos)
            self.renders[#self.renders + 1] = {
                x = pos.X,
                y = pos.Y,
                sx = self.Scale.X,
                sy = self.Scale.Y,
            }
        end
        sprites[#sprites + 1] = spr
        return spr
    end

    _G._IsaacLanCommand = function(action, value)
        commands[#commands + 1] = { action = action, value = value }
    end

    _G._IsaacLan = {
        max_players = 10,
        menu_connection = function()
            return opts.savedHost or "", opts.savedPort or 10999
        end,
        menu_connection_save = function(host, port)
            savedConns[#savedConns + 1] = { host, port }
        end,
        menu_text_begin = function(val, kind)
            textOps[#textOps + 1] = { op = "begin", val = val, kind = kind }
        end,
        menu_text_end = function()
            textOps[#textOps + 1] = { op = "end" }
        end,
        net_steam_list = function()
            return opts.rooms or {}
        end,
        menu_official = opts.menuOfficial,
        netfix = {
            product_name = "Seamless Coop",
            display_version = "0.13.1",
            enabled = function(name)
                if name == "steam_ice" then
                    return opts.steamIce == true
                end
                return false
            end,
            online_file = function(name, content)
                if content ~= nil then
                    files[name] = content
                    return true
                end
                return files[name]
            end,
            online_mods = function()
                return opts.mods or {}, opts.modsEnabled ~= false
            end,
            last_server = function()
                if opts.lastAddr then
                    return opts.lastAddr, opts.lastName or ""
                end
            end,
        },
    }

    local assets = {
        [10] = {
            GetStringWidthUTF8 = function(_, s)
                return #tostring(s) * 5
            end,
        },
        [12] = {
            GetStringWidthUTF8 = function(_, s)
                return #tostring(s) * 6
            end,
        },
        [16] = {
            GetStringWidthUTF8 = function(_, s)
                return #tostring(s) * 8
            end,
        },
        panel = function(_, modes)
            panelCalls[#panelCalls + 1] = modes
        end,
        pointer = function(_, x, y)
            pointerCalls[#pointerCalls + 1] = { x = x, y = y }
        end,
        fill = {
            Render = function()
                fillCalls = fillCalls + 1
            end,
        },
    }

    local function textFn(str, x, y, size, color)
        assert(color.isFontColor, "Font requires KColor")
        drawnTexts[#drawnTexts + 1] = { text = str, x = x, y = y, size = size }
    end
    local function hitFn(x, y, width, height)
        local m = opts.mouse
        return m and m.x >= x and m.x < x + width and m.y >= y and m.y < y + height
    end

    local mod = assert(loadfile(directory .. "/online_entry.lua"))()
    local ui = { page = "modes" }

    local function resetFrame()
        panelCalls = {}
        pointerCalls = {}
        drawnTexts = {}
    end

    local function draw(status, key, clicked, moved, typed)
        resetFrame()
        return mod.render(
            ui,
            status or { steamAvailable = true, steamBusy = false },
            assets,
            _G.Vector(0, 0),
            textFn,
            hitFn,
            key or 0,
            clicked == true,
            moved == true,
            typed,
            endpoint
        )
    end

    local function hasText(needle)
        for _, item in ipairs(drawnTexts) do
            if tostring(item.text):find(needle, 1, true) then
                return true
            end
        end
        return false
    end

    return {
        mod = mod,
        ui = ui,
        files = files,
        commands = commands,
        textOps = textOps,
        savedConns = savedConns,
        sprites = sprites,
        draw = draw,
        hasText = hasText,
        panelCalls = function()
            return panelCalls
        end,
        pointerCalls = function()
            return pointerCalls
        end,
        fillCalls = function()
            return fillCalls
        end,
    }
end

-- 1. Embedded raw literal delimiter guard on module source.
do
    local fh = assert(io.open(directory .. "/online_entry.lua", "rb"))
    local src = fh:read("*a")
    fh:close()
    expect(
        not src:find(')IsaacLAN"', 1, true),
        "online_entry.lua must not contain raw literal terminator"
    )
    expect(
        not src:find("bossoverlay_whiteout", 1, true),
        "online_entry.lua must not use bossoverlay_whiteout"
    )
end

-- 2. M.sortRooms ordering: friendHost -> joinable -> ascending pingMs (nil last) -> alphabetical.
do
    local env = makeEnv()
    local sorted = env.mod.sortRooms({
        { id = "r1", name = "Zebra", friendHost = false, players = 1, limit = 4, pingMs = 15 },
        { id = "r2", name = "Alpha", friendHost = false, players = 1, limit = 4, pingMs = 15 },
        { id = "r3", name = "FullFriend", friendHost = true, players = 4, limit = 4, pingMs = 5 },
        {
            id = "r4",
            name = "OpenFriendSlow",
            friendHost = true,
            players = 1,
            limit = 4,
            pingMs = 60,
        },
        {
            id = "r5",
            name = "OpenFriendFast",
            friendHost = true,
            players = 2,
            limit = 4,
            pingMs = 20,
        },
        { id = "r6", name = "NoPing", friendHost = false, players = 1, limit = 4, pingMs = nil },
    })
    equal(sorted[1].id, "r5", "sortRooms[1] open friend fastest")
    equal(sorted[2].id, "r4", "sortRooms[2] open friend slower")
    equal(sorted[3].id, "r3", "sortRooms[3] full friend after open friends")
    equal(sorted[4].id, "r2", "sortRooms[4] non-friend alphabetical tiebreak")
    equal(sorted[5].id, "r1", "sortRooms[5] non-friend Zebra")
    equal(sorted[6].id, "r6", "sortRooms[6] nil ping last")
end

-- 3. Home panel layout & steam_ice direct/relay status toggle.
do
    local envIce = makeEnv({ steamIce = true })
    envIce.draw({ steamAvailable = true, steamBusy = false })
    equal(envIce.panelCalls()[1], true, "home renders centered panel (modes=true)")
    equal(#envIce.pointerCalls(), 1, "home draws Isaac pointer arrow")
    equal(envIce.fillCalls(), 0, "home never draws bossoverlay fill rectangles")
    expect(envIce.hasText("优先直连・自动中继"), "steam_ice=true shows direct-first hint")
    expect(envIce.hasText("和好友一起玩"), "home renders Play with Friends")
    expect(envIce.hasText("常驻服务器"), "home renders Servers & IP")
    expect(envIce.hasText("更多与设置"), "home renders More & Settings")

    local envRelay = makeEnv({ steamIce = false })
    envRelay.draw({ steamAvailable = true, steamBusy = false })
    expect(
        envRelay.hasText("遵循 Steam 网络设置"),
        "steam_ice=false shows Steam default policy"
    )

    local envOffline = makeEnv({ steamIce = true })
    envOffline.draw({ steamAvailable = false, steamBusy = false })
    expect(envOffline.hasText("Steam 未连接"), "steamAvailable=false shows offline hint")
end

-- 4. Navigation: home -> friends -> back() -> home -> back() == false; plus join right-column room.
do
    local env = makeEnv({
        steamIce = true,
        rooms = {
            {
                id = "room-42",
                name = "HostRoom",
                friendHost = true,
                players = 1,
                limit = 4,
                pingMs = 28,
            },
        },
    })
    -- On home with no last_server: row 1 is Play with Friends.
    equal(env.mod.back(), false, "back() on home returns false to let Isaac exit menu")
    env.draw({ steamAvailable = true }, Key.enter)
    equal(env.mod.getState().view, "friends", "Enter on row 1 enters friends view")
    equal(env.commands[1].action, "steam_browse", "entering friends triggers steam_browse")

    env.draw({ steamAvailable = true })
    equal(env.panelCalls()[1], false, "friends renders two-column layout (modes=false)")
    expect(env.hasText("[好友] HostRoom"), "friends renders sorted friend host")

    -- Move Right to room list, press Enter to join.
    env.draw({ steamAvailable = true }, Key.right)
    equal(env.mod.getState().col, 2, "Right moves focus to right room list")
    env.draw({ steamAvailable = true }, Key.enter)
    equal(env.commands[2].action, "steam_join", "Enter in room list joins selected room")
    equal(env.commands[2].value, "room-42", "joins room-42")

    -- Reset ui.page and verify back() hierarchy returns to home, then false.
    env.ui.page = "modes"
    equal(env.mod.back(), true, "back() from friends returns true")
    equal(env.mod.getState().view, "home", "back() returns to home view")
    equal(env.mod.back(), false, "back() on home returns false")
end

-- 5. Servers view, unstretched seedunlockpaper modal, modal back() hierarchy, and Q delete.
do
    local env = makeEnv({
        servers = "106.14.141.81:10999\tAliyun",
        lastAddr = "127.0.0.1:10999",
        lastName = "LocalTest",
    })
    -- Row 1 is Continue: LocalTest, Row 2 is Friends, Row 3 is Servers & IP.
    env.draw(nil, Key.down)
    env.draw(nil, Key.down)
    env.draw(nil, Key.enter)
    equal(env.mod.getState().view, "servers", "enters servers view")

    -- Open Direct Connect modal (row 1).
    env.draw(nil, Key.enter)
    equal(env.mod.getState().modal, "direct", "opens direct modal")
    env.draw(nil, 0, false, false, "10.0.0.5:11000")
    equal(#env.sprites, 1, "modal loads seedunlockpaper sprite")
    equal(env.sprites[1].loaded, "gfx/ui/main menu/seedunlockpaper.anm2", "loads seedunlockpaper")
    equal(env.sprites[1].renders[1].sx, 1, "seedunlockpaper Scale.X is unstretched (1)")
    equal(env.sprites[1].renders[1].sy, 1, "seedunlockpaper Scale.Y is unstretched (1)")
    equal(env.sprites[1].renders[1].x, 240, "seedunlockpaper centered X = 240")
    equal(env.sprites[1].renders[1].y, 135, "seedunlockpaper centered Y = 135")

    -- back() closes modal first, staying on servers; second back() returns to home.
    equal(env.mod.back(), true, "back() closes modal")
    equal(env.mod.getState().modal, nil, "modal cleared")
    equal(env.mod.getState().view, "servers", "stays on servers after modal close")

    -- Press Right into saved server list and Q to delete saved server.
    env.draw(nil, Key.right)
    equal(env.mod.getState().col, 2, "Right enters saved server list")
    env.draw(nil, Key.del)
    equal(env.mod.getState().modal, "remove_server", "Q asks before removing")
    env.draw(nil, Key.enter)
    expect(env.files.servers ~= "", "default action keeps the server")
    env.draw(nil, 69) -- right shoulder
    env.draw(nil, Key.right)
    env.draw(nil, Key.enter)
    equal(env.files.servers, "", "confirmed shoulder action persists empty list")

    equal(env.mod.back(), true, "back() leaves servers")
    equal(env.mod.getState().view, "home", "returns to home")
end

-- 6. More view persists language toggle into prefs.
do
    local env = makeEnv({ prefs = "lang=zh\nping=1\n" })
    -- Home without lastAddr: 1=Friends, 2=Servers, 3=More.
    env.draw(nil, Key.down)
    env.draw(nil, Key.down)
    env.draw(nil, Key.enter)
    equal(env.mod.getState().view, "more", "enters more view")
    equal(env.mod.getState().lang, "zh", "starts in zh from prefs")

    -- Row 1 in More toggles language zh -> en and saves prefs.
    env.draw(nil, Key.enter)
    equal(env.mod.getState().lang, "en", "toggles language to en")
    expect(env.files.prefs:find("lang=en", 1, true) ~= nil, "persists lang=en in prefs")
end

-- Match the native renderer's first return value, and the actual command/port contract.
do
    local e = makeEnv()
    equal(e.draw(), true, "home remains visible")
    equal(e.draw(), true, "second frame remains visible")
    e.draw(nil, Key.down)
    e.draw(nil, Key.down)
    e.draw(nil, Key.down)
    equal(e.draw(nil, Key.enter), false, "explicit Back closes the native menu")
end
do
    local e = makeEnv()
    e.ui.port = "29506"
    e.draw(nil, Key.down)
    e.draw(nil, Key.enter) -- servers
    e.draw(nil, Key.down)
    e.draw(nil, Key.down)
    local nativeCommand = _IsaacLanCommand
    _IsaacLanCommand = function()
        error("Room closed")
    end
    equal(e.draw(nil, Key.enter), true, "recoverable failure does not close UI")
    expect(e.hasText("Room closed") and e.ui.page == "modes", "show reason on original page")
    _IsaacLanCommand = nativeCommand
    e.draw(nil, Key.enter)
    equal(e.commands[1].value, "29506", "retry with selected port")
    equal(e.ui.page, "lan", "transition only on successful host")
end
do
    local e = makeEnv({ servers = "地下室\t127.0.0.1:29506\ttft\nNext\t[::1]:10999\tcoop" })
    e.draw(nil, Key.down)
    e.draw(nil, Key.enter)
    e.draw(nil, Key.right)
    e.draw(nil, Key.enter)
    equal(e.commands[1].value, "127.0.0.1:29506", "released TSV joins by address")
    e.draw(nil, Key.del)
    e.draw(nil, Key.right)
    e.draw(nil, Key.enter)
    equal(e.files.servers, "Next\t[::1]:10999\tcoop", "edits preserve old names and modes")
end
do
    local e = makeEnv()
    e.draw(nil, Key.down)
    e.draw(nil, Key.enter)
    e.draw(nil, Key.enter)
    equal(e.draw(nil, Key.enter, false, false, "invalid"), true, "invalid address retains modal")
    equal(e.mod.getState().modal, "direct", "can correct invalid address")
    e.draw(nil, Key.enter, false, false, "[::1]:10999")
    equal(e.commands[1].value, "[::1]:10999", "Return connects using complete edit text")
    equal(e.mod.getState().modal, nil, "successful connect closes editor")
end
do
    local e = makeEnv()
    local scans = 0
    _IsaacLan.netfix.online_mods = function()
        scans = scans + 1
        return { { name = "Sample" } }, true
    end
    e.draw(nil, Key.down)
    e.draw(nil, Key.down)
    e.draw(nil, Key.enter)
    for _ = 1, 60 do
        e.draw()
    end
    equal(scans, 1, "60 settings frames reuse one directory scan")
    e.draw(nil, Key.down)
    e.draw(nil, Key.enter)
    equal(e.mod.showPing(), false, "HUD preference changes immediately")
    e.draw(nil, Key.down)
    e.draw(nil, Key.enter)
    e.draw()
    equal(scans, 1, "modal reuses the settings snapshot")
end

-- The two footer actions have separate hit regions and are reachable by keyboard.
do
    local mouse = { x = 0, y = 0 }
    local e = makeEnv({ mouse = mouse })
    e.draw(nil, Key.down)
    e.draw(nil, Key.enter)
    e.draw(nil, Key.enter)
    e.draw(nil, Key.down)
    e.draw(nil, Key.right)
    e.draw(nil, Key.enter)
    equal(e.mod.getState().modal, nil, "keyboard Cancel closes direct connect without joining")
    equal(#e.commands, 0, "keyboard Cancel sends no network command")
    e.draw(nil, Key.enter)
    mouse.x, mouse.y = 273, 155
    e.draw(nil, 0, true, true, "127.0.0.1:29506")
    equal(e.mod.getState().modal, nil, "click on right button cancels")
    equal(#e.commands, 0, "cancel hit region does not overlap connect")
    e.draw(nil, Key.enter)
    mouse.x = 192
    e.draw(nil, 0, true, true, "127.0.0.1:29506")
    equal(e.commands[1] and e.commands[1].action, "join", "left button connects")
end

-- The new entry is opt-in to the native feature; its code editor routes to the
-- standard lobby and never treats a code as an IP address.
do
    local e = makeEnv()
    _IsaacLan.net_roomcode = function() end
    for _ = 1, 3 do
        e.draw(nil, Key.down)
    end
    e.draw(nil, Key.enter)
    equal(e.mod.getState().view, "roomcode", "new room-code entry")
    e.draw(nil, Key.down)
    e.draw(nil, Key.enter)
    e.draw(nil, Key.enter, false, false, "short")
    equal(e.mod.getState().modal, "room_code", "invalid room code remains editable")
    e.draw(nil, 0, false, false, "abcd-efgh-ijklm")
    expect(not e.hasText("请输入 13 位"), "clear a stale error on editing")
    e.draw(nil, Key.enter, false, false, "abcd-efgh-ijklm")
    equal(e.commands[1].action, "room_join", "room code uses its own transport")
    equal(e.commands[1].value, "0:ABCDEFGHIJKLM", "paste normalizes case and separators")
    equal(e.ui.page, "lan", "uses native game lobby")
end

do
    local a, b = { id = "A", pingMs = 20 }, { id = "B", pingMs = 55 }
    local opts = { rooms = { a, b } }
    local e = makeEnv(opts)
    e.draw(nil, Key.enter)
    e.draw(nil, Key.right)
    a.pingMs = 80
    e.draw(nil, Key.enter)
    equal(e.commands[2].value, "A", "confirmation follows the room after a re-sort")
    opts.rooms = { b }
    e.draw(nil, Key.enter)
    equal(#e.commands, 2, "the same confirmation cannot join a replacement")
    opts.rooms = {}
    e.draw(nil, Key.enter)
    equal(#e.commands, 2, "an empty list cannot transfer confirmation to Create Room")
    e.draw({ steamAvailable = true, steamBusy = true })
    expect(e.hasText("正在刷新") and not e.hasText("暂无可加入"), "loading is not empty")
    e.draw({ steamAvailable = true, steamError = "无法获取公开房间" })
    expect(
        e.hasText("无法获取房间列表") and not e.hasText("暂无可加入"),
        "failure is not empty"
    )
end
do
    local e = makeEnv()
    _IsaacLan.net_roomcode = function() end
    for _ = 1, 3 do
        e.draw(nil, Key.down)
    end
    e.draw(nil, Key.enter)
    e.draw(nil, Key.down)
    e.draw(nil, Key.down)
    e.draw(nil, Key.enter)
    equal(e.mod.getState().modal, "code_pad", "controller entry uses the parchment pad")
    e.draw(nil, Key.enter) -- A
    e.draw(nil, Key.right)
    for _ = 1, 12 do
        e.draw(nil, Key.enter)
    end
    equal(#e.commands, 0, "the last letter alone never submits")
    e.draw(nil, Key.left) -- erase the last B
    e.draw(nil, Key.enter)
    e.draw(nil, Key.down) -- back to A
    e.draw(nil, Key.enter)
    e.draw(nil, Key.enter)
    equal(e.commands[1].value, "0:A" .. string.rep("B", 11) .. "A", "d-pad join after correction")
end
do
    local opts = { mouse = { x = 180, y = 155 } }
    local e = makeEnv(opts)
    _IsaacLan.net_roomcode = function() end
    for _ = 1, 3 do
        e.draw(nil, Key.down)
    end
    e.draw(nil, Key.enter)
    e.draw(nil, Key.down)
    e.draw(nil, Key.down)
    e.draw(nil, Key.enter)
    e.draw()
    expect(e.hasText("I/1"), "pad must show the 1 alias for I")
    equal(e.textOps[#e.textOps].kind, "room_code", "pad listens for keyboard paste")
    e.draw(nil, Key.down)
    e.draw(nil, Key.enter)
    equal(e.textOps[#e.textOps].val, "I", "pad inserts the canonical letter")
    e.draw(nil, 0, false, false, "I")
    equal(e.mod.getState().modal, "code_pad", "pad echo keeps controller navigation")
    e.draw(nil, 0, false, false, "abcd-efgh-1jklm")
    equal(e.mod.getState().modal, "room_code", "paste takes over from pad")
    equal(#e.commands, 0, "paste must not join implicitly")
    e.draw(nil, 0, false, true, "abcd-efgh-1jklm")
    equal(e.textOps[#e.textOps].op, "begin", "hover cannot steal text focus")
    e.draw(nil, Key.enter, false, false, "cmmu-kuqptj0dw")
    equal(e.commands[1] and e.commands[1].value, "0:CMMUKUQPTJODW", "aliases never reach the wire")
    equal(#e.commands, 1, "one join per confirmation")
end
do
    local e = makeEnv({ optionsLang = "de" })
    e.draw()
    expect(e.hasText("Play with Friends"), "Auto uses English for other game languages")
    Options.Language = "zh"
    e.draw()
    expect(e.hasText("和好友一起玩"), "Auto follows a language change")
end

if failures > 0 then
    os.exit(1)
end
print("online_entry_test: all assertions passed")
