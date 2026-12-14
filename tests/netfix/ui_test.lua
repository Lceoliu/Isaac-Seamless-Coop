-- Offline test of src/netfix/lua/strings.lua and ui.lua (switch ui, outer docs/DESIGN_UI.md 4.1, 4.3,
-- 4.4, 5): the string table, the language choice, failure -> two lines, the countdown strip's text
-- with "waiting for" numbered for a dedicated and an ordinary host, why Start Game is grey, the
-- online page's rows (Continue from the last server, nothing that leaves a room), Back in a lobby.
-- Usage: lua5.3 ui_test.lua <directory of src/netfix/lua> <directory of src/bridge>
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

local S = assert(loadfile(directory .. "/strings.lua"))()
local menuLocale = assert(loadfile(bridge .. "/presentation/menu_locale.lua"))()
local endpoint = assert(loadfile(bridge .. "/core/endpoint.lua"))()

-- A world for the module: switches, natives, the poll status.
local world
local function load(switches, extra)
    world = {
        status = { phase = 0, players = 0, transport = "udp" },
        last = nil,
        saved = {},
        joined = {},
        steam = {},
        hidden = 0,
        log = {},
    }
    _G._NetfixUi, _G._NetfixRoster = nil, nil
    _G.Isaac = {
        DebugString = function(line)
            world.log[#world.log + 1] = line
        end,
    }
    _G.Options = { Language = "zh" }
    _G._IsaacLanStatus = function()
        return world.status
    end
    _G._IsaacLan = {
        max_players = 10,
        presentation_assets = { native_lobby = true },
        net_phases = function()
            return {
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
        end,
        net_join = function(ip, port)
            world.joined[#world.joined + 1] = { ip, port }
            return true
        end,
        net_steam = function(operation)
            world.steam[#world.steam + 1] = operation
            return true, ""
        end,
        netfix = {
            version = "0.13.1+netfix.16",
            product_name = "Seamless Coop",
            product_name_zh = "Seamless Coop",
            enabled = function(name)
                return switches[name] == true
            end,
            hidden_seats = function()
                return world.hidden
            end,
            last_server = function()
                if world.last then
                    return world.last.address, world.last.name
                end
            end,
            remember_server = function(address, name)
                world.saved[#world.saved + 1] = { address, name }
                world.last = { address = address, name = name }
                return true
            end,
        },
    }
    local roster = assert(loadfile(directory .. "/roster.lua"))()
    _G._IsaacLanModules = {
        ["netfix/strings"] = S,
        ["netfix/roster"] = roster,
        ["core/endpoint"] = endpoint,
    }
    if extra then
        extra()
    end
    return assert(loadfile(directory .. "/ui.lua"))()
end

-- The string table: both copies have the same keys and the same format directives (DESIGN_UI 5).
do
    local function directives(value)
        local list = {}
        for d in value:gmatch("%%[%-%d%.]*[sdq%%]") do
            list[#list + 1] = d
        end
        return table.concat(list, " ")
    end
    for _, pair in ipairs({ { S.zh, S.en, "en" }, { S.en, S.zh, "zh" } }) do
        for key, value in pairs(pair[1]) do
            expect(pair[2][key] ~= nil, "missing translation " .. pair[3] .. "." .. key)
            if pair[2][key] then
                equal(directives(pair[2][key]), directives(value), "directives of " .. key)
            end
        end
    end
    for key in pairs(S.upstream.zh) do
        expect(S.upstream.en[key] ~= nil, "missing English change of upstream " .. key)
    end
    for key in pairs(S.upstream.en) do
        expect(S.upstream.zh[key] ~= nil, "missing Chinese change of upstream " .. key)
    end
    for lang, copy in pairs({ zh = S.zh, en = S.en, uzh = S.upstream.zh, uen = S.upstream.en }) do
        for key, value in pairs(copy) do
            local where = lang .. "." .. key
            expect(not value:find("Isaac LAN", 1, true), "upstream's name in " .. where)
            expect(
                not value:find("!", 1, true) and not value:find("！", 1, true),
                "! in " .. where
            )
            -- The game's menu font has no U+00B7 or U+2022 (lab glyph probe, UI phase 1 B).
            expect(
                not value:find("\u{B7}", 1, true) and not value:find("\u{2022}", 1, true),
                "missing glyph in " .. where
            )
            for _, word in ipairs({
                "UDP",
                "协议",
                "构建",
                "同步",
                "protocol",
                "build",
                "sync",
            }) do
                expect(not value:lower():find(word:lower(), 1, true), word .. " in " .. where)
            end
        end
    end
end

-- Language: Chinese only for a Chinese game; every other language is English (P4).
do
    local M = load({ ui = true })
    equal(M.language("zh"), "zh", "zh")
    for _, other in ipairs({ "en", "jp", "kr", "ru", "de", "es", "fr", "", false }) do
        equal(M.language(other), "en", "language " .. tostring(other))
    end
    equal(M.language(nil), "en", "no language")
    _G.Options = { Language = "zh" }
    equal(M.lang(), "zh", "lang follows Options.Language")
    _G.Options = { Language = "en" }
    equal(M.lang(), "en", "lang follows Options.Language (en)")
    _G.Options = nil
    equal(M.lang(), "en", "no Options")
    -- The translator: our change first, then upstream's tables; one function per language.
    local zh, en = M.locale(menuLocale, "zh"), M.locale(menuLocale, "en")
    expect(M.locale(menuLocale, "zh") == zh and M.locale(menuLocale, "jp") == en, "cached")
    equal(zh("局域网联机"), "局域网与服务器", "zh: changed upstream row")
    equal(en("局域网联机"), "LAN & Servers", "en: changed upstream row")
    equal(zh("重连游戏"), "重连", "zh: Reconnect")
    equal(en("离开游戏"), "Leave", "en: Leave")
    equal(en("开始游戏"), "Start", "en: shorter, so the reason fits next to it")
    equal(en("准备"), "Ready", "en: upstream's English table")
    equal(zh("开始游戏"), "开始游戏", "zh: upstream source")
    equal(en("端口：%s", "31710"), "Port: 31710", "en: formatted upstream")
    equal(
        zh("Host connection timed out"),
        "连接房主超时",
        "zh: upstream's Chinese error table"
    )
    equal(M.versionNumber("0.13.1+netfix.16"), "16", "version number")
    equal(M.versionNumber("1.0.0+coop.28"), "v1.0.0", "release version")
    equal(M.versionNumber("0.13.1"), nil, "upstream version has no number")
end

-- Failures -> two lines (DESIGN_UI 4.3), in both languages.
do
    local M = load({ ui = true })
    local target = "127.0.0.1:31710"
    local joining = { target = target, reached = false }
    local inRoom = { target = target, reached = true }
    local cases = {
        {
            "timeout",
            { error = "Host connection timed out" },
            joining,
            "连不上 127.0.0.1:31710",
            "确认地址和端口，或者服务器是否开着",
            "Cannot reach 127.0.0.1:31710",
        },
        { "timeout", { error = "Handshake timed out" }, joining, "连不上 127.0.0.1:31710" },
        {
            "timeout",
            { error = "Cannot resolve host name to an IPv4/IPv6 address" },
            joining,
            "连不上 127.0.0.1:31710",
        },
        {
            "version",
            {
                compatibilityError = {
                    reason = "version",
                    localVersion = "0.13.1+netfix.15",
                    remoteVersion = "0.13.1+netfix.16",
                },
            },
            joining,
            "版本不一致：你是 15，服务器是 16",
            "请把 Seamless Coop 更新到 16",
            "Versions differ: you have 15, the server has 16",
        },
        {
            "version",
            {
                compatibilityError = {
                    reason = "version",
                    localVersion = "0.13.1+netfix.16",
                    remoteVersion = "0.13.1+netfix.15",
                },
            },
            joining,
            "版本不一致：你是 16，服务器是 15",
            "服务器要更新到 16",
        },
        {
            "foreign",
            {
                compatibilityError = {
                    reason = "version",
                    localVersion = "0.13.1+netfix.16",
                    remoteVersion = "0.13.1",
                },
            },
            joining,
            "服务器不是Seamless Coop",
            "请让服务器也装上Seamless Coop",
        },
        {
            "build",
            {
                compatibilityError = {
                    reason = "fingerprint",
                    localVersion = "0.13.1+netfix.16",
                    remoteVersion = "0.13.1+netfix.16",
                },
            },
            joining,
            "你和服务器的安装文件不一样",
            "请重新安装同一个安装包",
            "Your installation differs from the server's",
        },
        {
            "build",
            {
                compatibilityError = {
                    reason = "protocol",
                    localVersion = "a",
                    remoteVersion = "b",
                },
            },
            joining,
            "你和服务器的安装文件不一样",
        },
        {
            "game",
            {
                compatibilityError = {
                    reason = "luaRuntime",
                    localVersion = "5.3",
                    remoteVersion = "5.4",
                },
            },
            joining,
            "你和服务器的游戏版本不一样",
        },
        {
            "unverified",
            { compatibilityError = { reason = "unavailable", localVersion = "x" } },
            joining,
            "没能核对服务器的版本",
        },
        {
            "started",
            { error = "Peer: Only original players can rejoin" },
            joining,
            "这局已经开始了",
            "等这局结束再加入",
            "This run has already started",
        },
        {
            "host_left",
            { error = "Peer left the session" },
            joining,
            "房主离开了",
            nil,
            "The host left",
        },
        {
            "code_routes_failed",
            { error = "Room code: Direct and relay connections failed" },
            { code = "ABCDEFGHIJKLM" },
            "直连和中继均未连通",
            "请重试，或改用 Steam 好友房",
            "Direct and relay failed",
        },
        {
            "code_direct_failed",
            { error = "Room code: UDP direct connection failed; use a Steam friends room" },
            { code = "ABCDEFGHIJKLM" },
            "房间码有效，直连超时",
            "请改用 Steam 好友房",
            "Direct connection timed out",
        },
        {
            "code_closed",
            { error = "Room code: room service 404: unknown or expired room" },
            { code = "ABCDEFGHIJKLM" },
            "房间码已失效",
        },
        {
            "code_full",
            { error = "Room code: room service 409: room full" },
            { code = "ABCDEFGHIJKLM" },
            "房间已满",
        },
        { "host_left", { error = "Peer left the session" }, inRoom, "房主离开了" },
        -- The host removed this guest after 60 s of loading (net/session.cpp, "Peer: " + reason).
        {
            "kicked",
            { error = "Peer: Player loading timed out" },
            inRoom,
            "载入太久，你已离开这局",
            "再加入一次，不行就重启游戏",
            "Loading took too long, you left the run",
        },
        -- netfix/session_guard.lua gave up: net_fail's reason after bridgeFailure's prefix.
        {
            "guard",
            { error = "Game initialization failed: virtual input unavailable" },
            inRoom,
            "你的游戏没能开始载入",
            "再加入一次，不行就重启游戏",
            "Your game could not start loading",
        },
        -- Steam: the owner left; the room is closed (no address, no Reconnect row).
        {
            "host_left_steam",
            { error = "Steam 房主已离开", transport = "steam" },
            inRoom,
            "房主离开了",
            "房间已关闭，等房主再邀请你",
            "The host left",
        },
        {
            "host_left_steam",
            { error = "Peer left the session", transport = "steam" },
            { steam = true },
            "房主离开了",
        },
        {
            "lost",
            { error = "Host state transfer timed out" },
            inRoom,
            "和服务器的连接断了",
        },
        { "lost", { error = "Handshake timed out" }, inRoom, "和服务器的连接断了" },
        { "other", { error = "Cannot bind UDP transport" }, nil, "无法绑定 UDP 端口" },
    }
    local zh, en = M.locale(menuLocale, "zh"), M.locale(menuLocale, "en")
    for _, case in ipairs(cases) do
        local kind, a, b = M.failure(case[2], "", case[3])
        equal(kind, case[1], "failure kind " .. case[4])
        local lines = M.failureLines("zh", kind, a, b, target, zh)
        equal(lines[1], case[4], "zh line 1 of " .. case[1])
        if case[5] then
            equal(lines[2], case[5], "zh line 2 of " .. case[1])
        end
        if case[1] ~= "lost" and case[1] ~= "host_left" and case[1] ~= "other" then
            expect(#lines == 2, "two lines for " .. case[1])
        end
        if case[6] then
            local english = M.failureLines("en", kind, a, b, target, en)
            equal(english[1], case[6], "en line 1 of " .. case[1])
            expect(#english == #lines, "same number of English lines for " .. case[1])
        end
    end
    -- The network error argument stands in for an empty status error.
    equal(M.failure({ error = "" }, "Host connection timed out", joining), "timeout", "fallback")
    equal(M.failure({ error = "" }, "", joining), nil, "no failure")
    -- The room is full: upstream drops the extra connection silently, so phase 1 shows a timeout.
    equal(M.failure({ error = "Host connection timed out" }, "", joining), "timeout", "room full")
    -- A Steam session never gets an address kind (STEAM_PATH 3.3), whatever attempt is left over
    -- from an earlier direct join, reached or not.
    for _, old in ipairs({ joining, inRoom, { steam = true }, false }) do
        for _, message in ipairs({
            "Host connection timed out",
            "Handshake timed out",
            "Host state transfer timed out",
            "Steam P2P connection unavailable",
        }) do
            local kind, a = M.failure({ error = message, transport = "steam" }, "", old or nil)
            expect(
                kind == "other" and a == message,
                "Steam " .. message .. " with an old attempt: " .. tostring(kind)
            )
            for _, lang in ipairs({ "zh", "en" }) do
                for _, line in ipairs(M.failureLines(lang, kind, a, nil, target, zh)) do
                    expect(not line:find(target, 1, true), "no old address in a Steam failure")
                    expect(
                        line ~= M.text(lang, "timeout_2") and line ~= M.text(lang, "lost_1"),
                        "no address advice in a Steam failure: " .. line
                    )
                end
            end
        end
    end
    -- A Steam attempt on a status that no longer says Steam: still no address kind.
    equal(
        M.failure({ error = "Handshake timed out", transport = "udp" }, "", { steam = true }),
        "other",
        "Steam attempt"
    )
    -- The host itself is never "removed while loading" or "the host left".
    equal(
        M.failure({ error = "Peer: Player loading timed out", hosting = 1 }, "", nil),
        "other",
        "host: not kicked"
    )
    equal(
        M.failure({ error = "Steam 房主已离开", hosting = 1, transport = "steam" }, "", nil),
        "other",
        "host: not host_left"
    )
    -- While upstream recovers the guest (net_fail puts it there), the line says what happened.
    equal(
        M.recoveringLine("zh", { error = M.GUARD_FAILURE }, nil),
        "你的游戏没能开始载入",
        "recovering after the guard"
    )
    equal(
        M.recoveringLine("en", { error = "Peer: Player loading timed out" }, nil),
        "Loading took too long, you left the run",
        "recovering after a removal"
    )
    equal(M.recoveringLine("zh", { error = "" }, nil), "和服务器的连接断了", "recovering")
end

-- The countdown strip: who is still not ready, numbered as the players see it.
do
    local M = load({ ui = true })
    local DEDICATED, ORDINARY = 1, 0
    -- Dedicated host: seat 0 is the server; guests in seats 1-3 are P1-P3.
    local dedicated = { players = 4, ready0 = 1, ready1 = 1, ready2 = 0, ready3 = 0 }
    equal(
        M.countdownText("zh", 1, 16, dedicated, DEDICATED),
        "16 秒后开局・还在等 P2、P3",
        "dedicated: waiting for P2 and P3"
    )
    equal(
        M.countdownText("en", 1, 16, dedicated, DEDICATED),
        "Starts in 16 s, waiting for P2, P3",
        "dedicated: English"
    )
    -- Ordinary host: seat n is P(n + 1).
    local ordinary = { players = 3, ready0 = 1, ready1 = 0, ready2 = 1 }
    equal(
        M.countdownText("zh", 1, 9, ordinary, ORDINARY),
        "9 秒后开局・还在等 P2",
        "ordinary: seat 1 is P2"
    )
    -- A dedicated host's seat 0 is never waited for, even if its ready flag were off.
    equal(
        M.countdownText("zh", 1, 5, { players = 2, ready0 = 0, ready1 = 0 }, DEDICATED),
        "5 秒后开局・还在等 P1",
        "dedicated: the server is not waited for"
    )
    equal(M.countdownText("zh", 2, 0, dedicated, DEDICATED), "即将开局", "starting now")
    equal(M.countdownText("en", 2, 0, dedicated, DEDICATED), "Starting now", "starting now (en)")
    equal(M.countdownText("zh", 0, 0, dedicated, DEDICATED), nil, "no countdown")
    equal(
        M.countdownText("zh", 1, 3, { players = 2, ready0 = 1, ready1 = 1 }, DEDICATED),
        "3 秒后开局",
        "nobody to wait for"
    )
    -- Start Game greyed out (the host's own lobby, ordinary host).
    equal(M.startReason("zh", { players = 1, ready0 = 1 }, ORDINARY), "还差 1 人", "alone")
    equal(M.startReason("en", { players = 1, ready0 = 1 }, ORDINARY), "1 more needed", "alone (en)")
    equal(
        M.startReason("zh", { players = 2, ready0 = 1, ready1 = 0 }, ORDINARY),
        "P2 没准备",
        "P2 not ready"
    )
    equal(
        M.startReason("zh", { players = 3, ready0 = 0, ready1 = 1, ready2 = 0 }, ORDINARY),
        "P1、P3 没准备",
        "two not ready"
    )
    local _, short =
        M.startReason("en", { players = 3, ready0 = 0, ready1 = 1, ready2 = 0 }, ORDINARY)
    equal(short, "2 not ready", "short form for two or more")
    equal(
        M.startReason("en", { players = 2, ready0 = 1, ready1 = 0 }, ORDINARY),
        "P2 not ready",
        "P2 not ready (en)"
    )
    equal(
        M.startReason("zh", { players = 2, ready0 = 1, ready1 = 1, eligible1 = false }, ORDINARY),
        "P2 没准备",
        "not eligible counts as not ready"
    )
    equal(M.startReason("zh", { players = 2, ready0 = 1, ready1 = 1 }, ORDINARY), nil, "all set")
    equal(
        M.startReason("zh", { players = 2, ready0 = 1, ready1 = 1 }, ORDINARY, 3),
        "还差 1 人",
        "a challenge for 3"
    )
    equal(
        M.startReason("zh", { players = 3, ready0 = 1, ready1 = 1, ready2 = 1 }, ORDINARY, 2),
        nil,
        "too many for the challenge: the row says it"
    )
    -- Dedicated numbering for the same question (the server's own screen).
    equal(
        M.startReason("zh", { players = 3, ready0 = 1, ready1 = 1, ready2 = 0 }, DEDICATED),
        "P2 没准备",
        "dedicated: seat 2 is P2"
    )
    -- The host's own Start row (an ordinary host is seat 0, P1 to itself): its own seat not ready
    -- reads "You're not ready"; everyone ready and the row usable reads "Ready to start".
    local hostNotReady = { slot = 0, players = 2, ready0 = 0, ready1 = 1 }
    equal(M.startNote("zh", false, hostNotReady, ORDINARY), "你还没准备", "host not ready")
    equal(M.startNote("en", false, hostNotReady, ORDINARY), "You're not ready", "host (en)")
    hostNotReady.ready1 = 0
    equal(M.startNote("zh", false, hostNotReady, ORDINARY), "你还没准备", "host and P2")
    local reason, _, ready =
        M.startNote("zh", false, { slot = 0, players = 2, ready0 = 1, ready1 = 0 }, ORDINARY)
    expect(reason == "P2 没准备" and not ready, "a guest not ready: named")
    reason, _, ready = M.startNote("zh", false, { slot = 0, players = 1, ready0 = 1 }, ORDINARY)
    expect(reason == "还差 1 人" and not ready, "alone: still missing")
    reason, _, ready =
        M.startNote("zh", true, { slot = 0, players = 2, ready0 = 1, ready1 = 1 }, ORDINARY)
    expect(reason == "可以开始了" and ready, "everyone ready: can start")
    equal(
        M.startNote("en", true, { slot = 0, players = 2, ready0 = 1, ready1 = 1 }, ORDINARY),
        "Ready to start",
        "can start (en)"
    )
    equal(
        M.startNote("zh", true, { slot = 0, players = 3, ready0 = 1, ready1 = 1 }, DEDICATED),
        nil,
        "a dedicated server starts by itself: no note"
    )
    -- Not the host's seat: the old wording, by number.
    equal(
        M.startReason("zh", { players = 2, ready0 = 0, ready1 = 1 }, ORDINARY, 0, 1),
        "P1 没准备",
        "someone else reading"
    )
    -- Titles.
    equal(M.roomTitle("zh", DEDICATED, "北京一号"), "北京一号", "server name")
    equal(M.roomTitle("zh", DEDICATED, nil), "专用服务器", "unnamed server")
    equal(M.roomTitle("en", DEDICATED, nil), "Dedicated Server", "unnamed server (en)")
    equal(M.roomTitle("zh", ORDINARY, "ignored"), "P1 的房间", "ordinary room")
    equal(M.roomTitle("en", ORDINARY), "P1's Room", "ordinary room (en)")
    -- Address line.
    equal(
        M.footer("zh", true, "192.168.1.5 / 10.0.0.2", 29506),
        "局域网地址：192.168.1.5:29506 / 10.0.0.2:29506",
        "host footer"
    )
    equal(M.footer("zh", true, "", 29506), nil, "host without a LAN address")
    equal(
        M.footer("en", true, "192.0.2.1 / 192.0.2.1 / 172.20.0.3 / 8.8.8.8 / 192.168.0.9", 1),
        "LAN address: 172.20.0.3:1 / 192.168.0.9:1",
        "host footer: private ranges first, each once, two at most"
    )
    equal(M.footer("en", false, "x", 1, "1.2.3.4:31710"), "Address: 1.2.3.4:31710", "guest footer")
end

-- Line breaking and fitting (measure: 10 per Chinese character, 5 per other character).
do
    local M = load({ ui = true })
    local function measure(value)
        local width = 0
        for _, code in utf8.codes(value) do
            width = width + (code > 0x2e7f and 10 or 5)
        end
        return width
    end
    local lines = M.wrap("确认地址和端口，或者服务器是否开着", 150, measure)
    expect(#lines == 2 and measure(lines[1]) <= 150, "Chinese wraps by width")
    equal(lines[1], "确认地址和端口，", "Chinese breaks after the comma")
    equal(
        table.concat(lines),
        "确认地址和端口，或者服务器是否开着",
        "nothing lost"
    )
    lines = M.wrap("正在连接 127.0.0.1:31799…", 100, measure)
    equal(lines[1], "正在连接", "a space is always a good break")
    equal(lines[2], "127.0.0.1:31799…", "the address stays whole")
    lines = M.wrap("Check the address and port, and that the server is running", 150, measure)
    for _, line in ipairs(lines) do
        expect(measure(line) <= 150 and line:sub(1, 1) ~= " ", "English line fits: " .. line)
    end
    equal(
        table.concat(lines, " "),
        "Check the address and port, and that the server is running",
        "words kept"
    )
    lines = M.wrap("一二三四五六七八九十一二三四，", 150, measure)
    expect(#lines == 1, "punctuation does not start a line")
    equal(M.fit("短", 100, measure), "短", "fits")
    expect(measure(M.fit(string.rep("长", 20), 100, measure)) <= 100, "cut with an ellipsis")
    -- Titles: drawn smaller (to 0.8) rather than cut; only beyond that cut. 10 units per character.
    local tens = function(value)
        return 10 * utf8.len(value)
    end
    local title, width = M.fitTitle("Dedicated Server", 146, tens) -- 160 wide
    expect(title == "Dedicated Server" and width == 146, "a title up to 1.25x the width: not cut")
    title = M.fitTitle(string.rep("x", 30), 146, tens) -- 300 wide
    expect(tens(title) <= 146 / 0.8 and title:sub(-3) == "…", "a longer title: cut, then scaled")
    equal(M.fitTitle("Basement 1", 146, tens), "Basement 1", "a short title as it is")
end

-- The online page (4.1): Continue first when there is a last server; nothing that leaves a room.
local function rowsOf(M, page, status, official, steam)
    local rows, commands = {}, {}
    local ui = { page = page, selection = 1, ip = "", port = "29506" }
    status.steamAvailable = steam
    local deps = {
        native = { menu_official = official and function() end or nil },
        hide = function()
            commands[#commands + 1] = "hide"
        end,
    }
    local function row(label, action)
        rows[#rows + 1] = { label = label, action = action }
    end
    local function command(action, value)
        commands[#commands + 1] = action .. (value and (" " .. value) or "")
        return true
    end
    local zh = M.locale(menuLocale, "zh")
    local owned = M.rows(row, ui, status, deps, command, zh)
    local labels = {}
    for _, item in ipairs(rows) do
        labels[#labels + 1] = item.label
    end
    return owned, table.concat(labels, "|"), rows, ui, commands
end
do
    local M = load({ ui = true })
    _G.Options = { Language = "zh" }
    local owned, labels = rowsOf(M, "modes", { phase = 0 }, true, true)
    expect(owned, "online page rows owned")
    equal(
        labels,
        "局域网与服务器|Steam 联机|官方联机|返回",
        "no last server: no Continue"
    )
    world.last = { address = "127.0.0.1:31710", name = "" }
    M = load({ ui = true })
    world.last = { address = "127.0.0.1:31710", name = "" }
    local rows, ui, commands
    owned, labels, rows, ui, commands = rowsOf(M, "modes", { phase = 0 }, true, true)
    equal(
        labels,
        "继续：127.0.0.1:31710|局域网与服务器|Steam 联机|官方联机|返回",
        "Continue first, by address"
    )
    rows[1].action()
    equal(commands[1], "join 127.0.0.1:31710", "Continue joins the last server")
    expect(
        ui.page == "lan" and ui.ip == "127.0.0.1" and ui.port == "31710",
        "and shows the LAN page"
    )
    -- A named server shows its name.
    M = load({ ui = true })
    world.last = { address = "10.0.0.5:29507", name = "北京一号" }
    owned, labels = rowsOf(M, "modes", { phase = 0 }, true, false)
    equal(
        labels,
        "继续：北京一号|局域网与服务器|官方联机|返回",
        "Continue by name, no Steam"
    )
    -- One of our joins under way: no Official row (STEAM_PATH 9.2).
    for what, status in pairs({
        ["Steam busy"] = { phase = 0, steamBusy = true },
        ["Steam invite"] = { phase = 0, steamInvite = "109775241234567890" },
        ["connecting"] = { phase = 1 },
    }) do
        owned, labels = rowsOf(M, "modes", status, true, true)
        expect(
            not labels:find("官方联机", 1, true),
            "no Official while " .. what .. ": " .. labels
        )
        expect(M.joining(status), "joining: " .. what)
    end
    expect(not M.joining({ phase = 0, steamBusy = false }), "idle: not joining")
    owned, labels = rowsOf(M, "modes", { phase = 0, steamBusy = false }, true, true)
    expect(labels:find("官方联机", 1, true) ~= nil, "idle: Official offered")
    -- In a room: neither Official nor Steam (both would leave it), no Continue.
    owned, labels = rowsOf(M, "modes", { phase = 2 }, true, true)
    equal(labels, "局域网与服务器|返回", "in a room")
    owned, labels = rowsOf(M, "modes", { phase = 3 }, true, true)
    equal(labels, "局域网与服务器|返回", "in a run")
    -- English game.
    _G.Options = { Language = "en" }
    owned, labels = rowsOf(M, "modes", { phase = 0 }, true, true)
    local en = M.locale(menuLocale, "en")
    expect(
        labels:sub(1, 37) == "Continue: 北京一号|LAN & Servers|",
        "English online page: " .. labels
    )
    _G.Options = { Language = "zh" }
    -- Connecting: one Cancel row.
    owned, labels, rows, ui, commands = rowsOf(M, "lan", { phase = 1, transport = "udp" })
    expect(owned and labels == "取消", "connecting: Cancel")
    rows[1].action()
    equal(commands[1], "close", "Cancel closes the attempt")
    -- Steam connecting stays upstream's.
    owned = rowsOf(M, "lan", { phase = 1, transport = "steam" })
    expect(not owned, "Steam connecting is upstream's")
    -- An ordinary LAN page is upstream's.
    owned = rowsOf(M, "lan", { phase = 0 })
    expect(not owned, "LAN page is upstream's")
end

-- Joining: the address goes into the last-server record once the lobby is reached; a lost host
-- offers Reconnect / Leave; Back in a lobby asks Stay / Leave.
do
    local M = load({ ui = true })
    _G._IsaacLan.net_join("127.0.0.1", 31710, "fp", "mods")
    expect(#world.joined == 1, "net_join still joins")
    world.status = { phase = 2, hosting = 0, players = 2, transport = "udp" }
    M.layout({ page = "lan" }, world.status, {}, 89, 23, "", nil, nil)
    expect(
        #world.saved == 1 and world.saved[1][1] == "127.0.0.1:31710" and world.saved[1][2] == "",
        "the lobby saves the server"
    )
    M.layout({ page = "lan" }, world.status, {}, 89, 23, "", nil, nil)
    expect(#world.saved == 1, "saved once")
    -- Back in a dedicated server's lobby before its name arrives: the saved name stays.
    world.last = { address = "127.0.0.1:31710", name = "Basement 1" }
    local fresh = load({ ui = true }, function()
        world.last = { address = "127.0.0.1:31710", name = "Basement 1" }
    end)
    _G._IsaacLan.net_join("127.0.0.1", 31710)
    world.status = { phase = 2, hosting = 0, players = 2, transport = "udp" }
    fresh.layout({ page = "lan" }, world.status, {}, 89, 23, "", nil, nil)
    expect(#world.saved == 0 and world.last.name == "Basement 1", "a lobby without a name keeps it")
    M = load({ ui = true })
    _G._IsaacLan.net_join("127.0.0.1", 31710, "fp", "mods")
    world.status = { phase = 2, hosting = 0, players = 2, transport = "udp" }
    M.layout({ page = "lan" }, world.status, {}, 89, 23, "", nil, nil)
    -- The host leaves: Reconnect / Leave.
    world.status = { phase = 4, error = "Peer left the session", transport = "udp" }
    local owned, labels, rows, ui, commands = rowsOf(M, "lan", world.status)
    equal(labels, "重连|离开", "lost: Reconnect / Leave")
    rows[1].action()
    equal(commands[1], "join 127.0.0.1:31710", "Reconnect joins the same address")
    rows[2].action()
    owned = rowsOf(M, "lan", world.status)
    expect(not owned, "Leave puts the failure away")
    -- Back.
    local backUi = { page = "lan", selection = 3 }
    expect(M.back(backUi, { phase = 2 }) and backUi.page == "netfixLeave", "Back in a lobby asks")
    owned, labels, rows, ui, commands = rowsOf(M, "netfixLeave", { phase = 2 })
    equal(labels, "留在房间|离开房间", "Stay first, Leave second")
    rows[1].action()
    expect(ui.page == "lan" and #commands == 0, "Stay keeps the room")
    owned, labels, rows, ui, commands = rowsOf(M, "netfixLeave", { phase = 2 })
    rows[2].action()
    equal(commands[1], "close", "Leave leaves")
    expect(M.back(backUi, { phase = 2 }) and backUi.page == "lan", "Back on the question stays")
    -- Not in a lobby: upstream's Back.
    expect(not M.back({ page = "rules" }, { phase = 2 }), "rules page: upstream's Back")
    -- The countdown strip moves the rows down; a failure puts its lines under the title.
    world.status = { phase = 0, error = "Host connection timed out", transport = "udp" }
    _G._IsaacLan.net_join("10.0.0.9", 29506)
    world.status = { phase = 4, error = "Host connection timed out", transport = "udp" }
    local font = {
        GetStringWidthUTF8 = function(_, value)
            return utf8.len(value) * 8
        end,
    }
    local y, gap = M.layout(
        { page = "lan" },
        world.status,
        { 1, 2, 3, 4, 5 },
        89,
        23,
        "",
        { [10] = font, [12] = font, [16] = font }
    )
    -- 8 px a character at 0.8 (6.4): both lines fit, two lines; the last row stays where it is
    -- without the note (89 + 4 * 23), the rows close up but not under 16.
    expect(y + 4 * gap <= 181 and y + 4 * gap >= 181 - 4, "last row keeps the paper's margin")
    expect(gap >= 16 and gap < 23 and y >= 78 + 2 * 11, "rows close up under the note")
end

-- B2 polish: a failure's lines (DESIGN_UI 4.3) in the paper at the smaller size, or on their own
-- strip under the paper when the rows would come closer than 16.
do
    local M = load({ ui = true })
    -- Measured from the lab frames: the small font is about 12 px a CJK character, 6 a letter.
    local function width(value)
        local w = 0
        for _, code in utf8.codes(value) do
            w = w + (code > 0x2e80 and 12 or 6)
        end
        return w
    end
    local function note(value)
        return width(value) * 0.75
    end
    local kinds = {
        "timeout",
        "version",
        "foreign",
        "build",
        "game",
        "unverified",
        "started",
        "kicked",
        "guard",
        "host_left_steam",
    }
    for _, lang in ipairs({ "zh", "en" }) do
        for _, kind in ipairs(kinds) do
            local lines = M.failureLines(lang, kind, "16", "14", "127.0.0.1:31799")
            local wrapped = M.noteLines(lines, note)
            local firsts, seconds = 0, 0
            for _, line in ipairs(wrapped) do
                if line.first then
                    firsts = firsts + 1
                else
                    seconds = seconds + 1
                end
            end
            local where = lang .. " " .. kind
            if lang == "zh" then
                -- Chinese: each line one line in the paper.
                equal(firsts, 1, where .. ": what happened, one line")
                equal(seconds, 1, where .. ": what to do, one line")
            else
                -- English: each sentence at most two lines, at most three in all.
                expect(
                    firsts <= 2 and seconds <= 2 and #wrapped <= 3,
                    where .. ": at most 2 + 2, 3 in all"
                )
            end
            -- On the strip (the small font at its own size, 300 wide) each sentence is one line.
            equal(#M.noteLines(lines, width, 300), 2, where .. ": strip lines")
        end
    end
    -- The rows: the last one stays put; closer than 16 -> the note goes under the paper.
    local start, gap, inside = M.noteLayout(2, 5, 89, 23)
    expect(
        inside and start + 4 * gap <= 181 and start + 4 * gap > 177 and gap >= 16,
        "2 lines inside"
    )
    start, gap, inside = M.noteLayout(3, 5, 89, 23)
    expect(inside and gap == 16 and start + 4 * gap == 181, "3 lines (English): rows at 16")
    start, gap, inside = M.noteLayout(4, 5, 89, 23)
    expect(not inside and start == 89 and gap == 23, "4 lines: strip, rows unchanged")
    start, gap, inside = M.noteLayout(1, 2, 157, 23)
    expect(inside and start == 157, "lost: two rows stay")
end

-- In a run (DESIGN_UI 4.5) -------------------------------------------------------------------------
do
    local M = load({ ui = true })
    -- Latency: over 120 ms, or always while the map key is held; never an unknown one.
    expect(not M.pingShown(120, false) and M.pingShown(121, false), "120 hidden, 121 shown")
    expect(M.pingShown(5, true) and M.pingShown(0, true), "map key: always")
    expect(not M.pingShown(-1, true) and not M.pingShown(nil, true), "no sample: nothing")
    -- Panel numbers: 3 s after a new floor or room, then a 0.5 s fade; the map key keeps them.
    equal(M.labelAlpha(0, false), 1, "at once")
    equal(M.labelAlpha(3000, false), 1, "3 s")
    expect(math.abs(M.labelAlpha(3250, false) - 0.5) < 1e-9, "fading")
    equal(M.labelAlpha(3500, false), 0, "faded")
    equal(M.labelAlpha(60000, true), 1, "map key")
    equal(M.labelAlpha(nil, false), 0, "no room yet")
    -- Dedicated server (seat 0 hidden), this guest is seat 1 (P1), the other is seat 2 (P2).
    local huds = { ["1"] = { x = 40, y = 30 }, ["2"] = { x = 400, y = 30 } }
    local status = { slot = 1, connected = 7, network1 = 30, network2 = 180 }
    local labels = M.panelLabels("zh", status, huds, 1, false, 1000)
    equal(#labels, 1, "own panel has nothing to show")
    equal(labels[1].seat, 2, "teammate's panel")
    equal(labels[1].label, "P2", "teammate: P2")
    equal(labels[1].ping, "180 ms", "teammate 180 ms, no sync word")
    labels = M.panelLabels("en", status, huds, 1, false, 5000)
    equal(#labels, 1, "after the fade only the high latency")
    equal(labels[1].label, nil, "number faded")
    equal(labels[1].ping, "180 ms", "latency stays")
    labels = M.panelLabels("en", status, huds, 1, true, 5000)
    equal(#labels, 2, "map key: both panels")
    equal(labels[1].ping, "30 ms", "map key: own latency")
    equal(labels[1].label, nil, "own panel: no number")
    equal(labels[2].label, "P2", "map key: number")
    status.network2 = 120
    equal(#M.panelLabels("zh", status, huds, 1, false, 5000), 0, "120 ms and faded: nothing")
    -- Ordinary host: seat 0 is P1 (no latency label, as upstream), this guest seat 1 is P2.
    huds = { ["0"] = { x = 400, y = 30 }, ["1"] = { x = 40, y = 30 } }
    labels = M.panelLabels("zh", { slot = 1, connected = 3, network1 = 200 }, huds, 0, false, 100)
    equal(labels[1].label, "P1", "ordinary host's panel: P1")
    equal(labels[1].ping, nil, "host's panel: no latency")
    equal(labels[2].ping, "200 ms", "own latency over 120")
    -- A hidden seat's panel (none should exist) gets nothing.
    labels = M.panelLabels(
        "zh",
        { slot = 1, connected = 7 },
        { ["0"] = { x = 1, y = 1 } },
        1,
        true,
        0
    )
    equal(#labels, 0, "hidden seat: nothing")

    -- Votes: "重开 1/2" and who has not voted, numbered by the roster.
    local line, waiting = M.voteText("zh", "restart", 2, 6, 1)
    equal(line, "重开 1/2", "dedicated: 1 of 2")
    equal(waiting, "等 P2", "dedicated: waiting for P2 (seat 2)")
    line, waiting = M.voteText("en", "skip", 2, 6, 1)
    equal(line, "Skip 1/2", "skip")
    equal(waiting, "Waiting for P2", "en waiting")
    line, waiting = M.voteText("zh", "restart", 1, 7, 0)
    equal(line, "重开 1/3", "ordinary host")
    equal(waiting, "等 P2、P3", "two missing")
    line, waiting = M.voteText("zh", "restart", 6, 6, 1)
    expect(line == "重开 2/2" and waiting == nil, "everyone voted")

    -- Pause: the banner names who paused; the others see who can resume.
    equal(M.pauseBanner("zh", 1), "P1 暂停了游戏", "banner zh")
    equal(M.pauseBanner("en", 2), "P2 paused the game", "banner en")
    local paused = { prepared = true, pause = 1, pauseOwner = 1, slot = 1 }
    equal(M.pauseWait("zh", paused, 1), nil, "the one who paused: no note")
    paused.slot = 2
    equal(M.pauseWait("zh", paused, 1), "等待 P1 继续", "the other: wait for P1")
    equal(M.pauseWait("en", paused, 1), "Waiting for P1 to resume", "en")
    paused.pause = 0
    equal(M.pauseWait("zh", paused, 1), nil, "not paused")

    -- The native pause menu's paper where the lab measured it (640 x 360 and 480 x 270).
    local left, top = M.pausePaper(640, 360)
    expect(math.abs(left - 286) < 0.5 and math.abs(top - 266) < 0.5, "pause paper at 640 x 360")
    left, top = M.pausePaper(480, 270)
    expect(math.abs(left - 174) < 0.5 and math.abs(top - 178.5) < 0.5, "pause paper at 480 x 270")

    -- The floor strip: shown after 0.5 s of waiting, the slow text after 20 s.
    equal(M.floorText("zh", nil), nil, "no wait")
    equal(M.floorText("zh", 400), nil, "too short to show")
    equal(M.floorText("zh", 600), "正在前往下一层…", "loading")
    equal(M.floorText("zh", 20000), "正在前往下一层…", "20 s still loading")
    equal(M.floorText("zh", 20001), "还在加载，网络可能不稳定", "after 20 s")
    equal(M.floorText("en", 25000), "Still loading, the connection may be unstable", "en slow")
    -- The wait: from a floor change within a run until the tick moves again.
    local floor = {}
    equal(M.floorStep(floor, "run1", 16, 100, 0), nil, "first look: no wait")
    equal(M.floorStep(floor, "run1", 16, 101, 33), nil, "same floor")
    equal(M.floorStep(floor, "run1", 32, 101, 1000), 0, "floor changed: wait starts")
    equal(M.floorStep(floor, "run1", 32, 101, 21500), 20500, "tick still: waiting")
    local waited, ended = M.floorStep(floor, "run1", 32, 102, 22000)
    expect(waited == nil and ended == true, "tick moved: the wait ends")
    equal(M.floorStep(floor, "run1", 32, 103, 22033), nil, "after the wait")
    equal(M.floorStep(floor, "run2", 16, 0, 30000), nil, "a new run is no floor change")

    -- Death: only while a teammate is still up.
    equal(
        M.ghostText("zh", true, true),
        "等待队友・进入下一层时复活",
        "down, teammate up"
    )
    equal(M.ghostText("en", true, true), "Waiting for your team, back on the next floor", "en")
    equal(M.ghostText("zh", true, false), nil, "everyone down: the death screen")
    equal(M.ghostText("zh", false, true), nil, "up")
    -- A mode's own strip (autochess, T13) replaces it while down, even with everyone down.
    equal(M.ghostText("zh", true, false, "mode"), "mode", "mode strip while down")
    equal(M.ghostText("zh", false, true, "mode"), nil, "mode strip only while down")

    -- Every shown player has a distinct colour, upstream's four first.
    local seen = {}
    for n = 1, _IsaacLan.max_players do
        local key = table.concat(M.playerColor(n), ",")
        expect(not seen[key], "distinct colour P" .. n)
        seen[key] = true
    end
    equal(table.concat(M.playerColor(1), ","), "240,75,75", "P1 upstream red")
    equal(table.concat(M.playerColor(4), ","), "94,226,112", "P4 upstream green")
    for n = -2, 20 do
        expect(M.playerColor(n) ~= nil, "colour for " .. n)
    end
    expect(
        M.playerColor(11) == M.playerColor(1) and M.playerColor(nil) == M.playerColor(1),
        "wraps"
    )

    -- Chat: our prefixes; the panel moves above a HUD panel in the lower left.
    equal(M.speakerPrefix("zh", { kind = "team" }, 1), "P1：", "speaker zh")
    equal(M.speakerPrefix("en", { kind = "team" }, 2), "P2: ", "speaker en")
    equal(M.speakerPrefix("zh", { command = true }, 1), "系统：", "system zh")
    equal(M.speakerPrefix("en", { command = true }, 1), "System: ", "system en")
    equal(M.speakerPrefix("en", { kind = "other" }, 1), "", "other lines: no prefix")
    local bounds = { x = 12, y = 248, width = 210, height = 96, bottom = 344 }
    local moved = M.chatBounds(bounds, { ["2"] = { x = 40, y = 330 } }, 640, 360)
    equal(moved.bottom, 330 - M.PANEL_TOP - 2, "above the panel's number line")
    equal(moved.y, moved.bottom - 96, "same height")
    equal(moved.x, 12, "same x")
    expect(
        M.chatBounds(bounds, { ["1"] = { x = 40, y = 30 } }, 640, 360) == bounds,
        "top panel: unchanged"
    )
    expect(
        M.chatBounds(bounds, { ["1"] = { x = 600, y = 330 } }, 640, 360) == bounds,
        "lower right: unchanged"
    )
end

-- What ended a guest's session stays on the menu once the game has left the run (STEAM_PATH 8.5:
-- upstream clears the error then) until Back or the next join; a Steam session's failure never
-- borrows an earlier direct join's address (STEAM_PATH 3.3).
do
    _G.KColor = function(...)
        return { ... }
    end
    local origin = { X = 0, Y = 0 }
    local function noop() end
    local font = {
        GetStringWidthUTF8 = function(_, value)
            return utf8.len(value) * 8
        end,
    }
    local assets = { [10] = font, [12] = font, [16] = font }
    -- A direct join that reached a room, then a Steam invite accepted, a run, a game over and the
    -- host leaving while this guest is on the death screen.
    local M = load({ ui = true })
    _G._IsaacLan.net_join("127.0.0.1", 39999)
    world.status = { phase = 2, hosting = 0, players = 2, transport = "udp" }
    M.layout({ page = "lan" }, world.status, {}, 89, 23, "", nil, nil)
    _G._IsaacLan.net_steam("accept", "", "mods")
    equal(world.steam[#world.steam], "accept", "net_steam still runs")
    world.status = { phase = 3, hosting = 0, prepared = true, players = 2, transport = "steam" }
    M.overlay(noop, origin, assets)
    world.status = {
        phase = 4,
        hosting = 0,
        prepared = true,
        transport = "steam",
        error = "Steam 房主已离开",
        steamError = "Steam 房主已离开",
    }
    M.overlay(noop, origin, assets)
    -- The game is back in the menu (session_guard's net_leave); upstream's error is gone.
    world.status = { phase = 0, hosting = 0, transport = "steam" }
    local kind, _, _, target = M.pageFailure({ page = "steam" }, world.status, "")
    equal(kind, "host_left_steam", "kept on the Steam page")
    equal(target, nil, "no address for a Steam room")
    local zh = M.locale(menuLocale, "zh")
    -- Laid out like the LAN page's failures (three rows: the lines take their strip under the paper).
    local y, gap = M.layout({ page = "steam" }, world.status, { 1, 2, 3 }, 89, 23, "", assets, zh)
    expect(y == 89 and gap == 23, "the Steam page's rows stay where they are")
    y = M.layout({ page = "steam" }, world.status, { 1, 2 }, 157, 23, "", assets, zh)
    expect(y == 157, "two rows: the lines fit above them")
    -- Upstream's own rows on the Steam page; no Reconnect for a closed Steam room.
    local owned = rowsOf(M, "steam", world.status, true, true)
    expect(not owned, "Steam page rows stay upstream's")
    -- Still there on the next frames, then Back (the Steam page's Back cancels) puts it away.
    M.overlay(noop, origin, assets)
    equal(M.pageFailure({ page = "steam" }, world.status, ""), "host_left_steam", "still kept")
    _G._IsaacLan.net_steam("cancel", "", "")
    equal(M.pageFailure({ page = "steam" }, world.status, ""), nil, "Back puts it away")
    M.overlay(noop, origin, assets)
    equal(M.pageFailure({ page = "steam" }, world.status, ""), nil, "and it stays away")

    -- Removed while loading (Steam): kept, then a new Steam join puts it away.
    M = load({ ui = true })
    _G._IsaacLan.net_steam("join", "1", "mods")
    world.status = {
        phase = 4,
        hosting = 0,
        transport = "steam",
        error = "Peer: Player loading timed out",
    }
    M.overlay(noop, origin, assets)
    world.status = { phase = 0, hosting = 0, transport = "udp" }
    equal(M.pageFailure({ page = "steam" }, world.status, ""), "kicked", "removal kept")
    equal(M.pageFailure({ page = "lan" }, world.status, ""), "kicked", "on the LAN page too")
    _G._IsaacLan.net_steam("create", "", "mods")
    equal(M.pageFailure({ page = "steam" }, world.status, ""), nil, "a new Steam room puts it away")

    -- Direct join, the host left at the death screen: kept with Reconnect / Leave, Back puts it
    -- away; a new direct join does too.
    M = load({ ui = true })
    _G._IsaacLan.net_join("10.0.0.9", 29506)
    world.status = { phase = 3, hosting = 0, prepared = true, players = 2, transport = "udp" }
    M.overlay(noop, origin, assets)
    world.status = {
        phase = 4,
        hosting = 0,
        prepared = true,
        transport = "udp",
        error = "Peer left the session",
    }
    M.overlay(noop, origin, assets)
    world.status = { phase = 0, hosting = 0, transport = "udp" }
    equal(M.pageFailure({ page = "lan" }, world.status, ""), "host_left", "UDP host left kept")
    local labels, rows, commands
    owned, labels, rows, _, commands = rowsOf(M, "lan", world.status)
    equal(labels, "重连|离开", "host left: Reconnect / Leave")
    rows[1].action()
    equal(commands[1], "join 10.0.0.9:29506", "Reconnect joins the same address")
    local lines = M.failureLines("zh", "host_left", nil, nil, "10.0.0.9:29506")
    expect(#lines == 1 and lines[1] == "房主离开了", "host left: one line")
    -- Back (upstream's own Back here: no Official and no Steam page in this world).
    expect(not M.back({ page = "lan", selection = 1 }, world.status), "upstream's Back")
    equal(M.pageFailure({ page = "lan" }, world.status, ""), nil, "Back puts it away (UDP)")
    owned = rowsOf(M, "lan", world.status)
    expect(not owned, "and the rows go")
    -- Kept again, then a new direct join puts it away.
    M = load({ ui = true })
    _G._IsaacLan.net_join("10.0.0.9", 29506)
    world.status = { phase = 4, hosting = 0, transport = "udp", error = "Peer left the session" }
    M.overlay(noop, origin, assets)
    world.status = { phase = 0, hosting = 0, transport = "udp" }
    equal(M.pageFailure({ page = "lan" }, world.status, ""), "host_left", "kept again")
    _G._IsaacLan.net_join("10.0.0.10", 29506)
    equal(M.pageFailure({ page = "lan" }, world.status, ""), nil, "a new join puts it away")
    -- Leave (our row) puts it away too.
    M = load({ ui = true })
    _G._IsaacLan.net_join("10.0.0.9", 29506)
    world.status = { phase = 4, hosting = 0, transport = "udp", error = "Peer left the session" }
    M.overlay(noop, origin, assets)
    world.status = { phase = 0, hosting = 0, transport = "udp" }
    owned, labels, rows = rowsOf(M, "lan", world.status)
    rows[2].action()
    equal(M.pageFailure({ page = "lan" }, world.status, ""), nil, "Leave puts it away")
    -- The host's own failures are never kept.
    M = load({ ui = true })
    world.status = { phase = 4, hosting = 1, transport = "udp", error = "Peer left the session" }
    M.overlay(noop, origin, assets)
    world.status = { phase = 0, hosting = 0, transport = "udp" }
    equal(M.pageFailure({ page = "lan" }, world.status, ""), nil, "host: nothing kept")

    -- A Steam failure drawn by the menu under its rows: never the old direct address or the
    -- address advice, even though that direct join reached a room.
    M = load({ ui = true })
    _G._IsaacLan.net_join("127.0.0.1", 39999)
    world.status = { phase = 2, hosting = 0, players = 2, transport = "udp" }
    M.layout({ page = "lan" }, world.status, {}, 89, 23, "", nil, nil)
    _G._IsaacLan.net_steam("accept", "", "mods")
    world.status = { phase = 4, hosting = 0, transport = "steam", error = "Handshake timed out" }
    local drawn = {}
    local function capture(value)
        drawn[#drawn + 1] = tostring(value)
    end
    local ui = { page = "lan", ip = "127.0.0.1", port = "39999" }
    M.layout(ui, world.status, { 1 }, 157, 23, "", assets, zh)
    M.messages("Handshake timed out", nil, nil, false)
    M.draw(capture, zh, ui, { { label = "x" } }, assets, origin, capture, "", nil, false)
    local all = table.concat(drawn, "\n")
    expect(all:find("联机握手超时", 1, true) ~= nil, "the Steam failure is drawn: " .. all)
    expect(not all:find("127.0.0.1", 1, true), "no old address: " .. all)
    expect(not all:find(M.text("zh", "timeout_2"), 1, true), "no address advice: " .. all)
    expect(not all:find(M.text("zh", "lost_1"), 1, true), "not 'connection lost': " .. all)
end

-- The host waiting for guests to load (STEAM_PATH 9.1).
do
    local M = load({ ui = true })
    local state = {}
    local waiting = M.loadingStep(state, 2, 3, 0)
    equal(#waiting, 0, "not yet")
    waiting = M.loadingStep(state, 2, 3, 1499)
    equal(#waiting, 0, "1.5 s not reached")
    waiting = M.loadingStep(state, 2, 3, 1500)
    equal(M.loadingText("zh", waiting, 0), "在等 P2 载入…", "after 1.5 s: P2")
    equal(M.loadingText("en", waiting, 0), "Waiting for P2 to load…", "English")
    equal(M.loadingText("zh", waiting, 1), "在等 P1 载入…", "dedicated numbering")
    waiting = M.loadingStep(state, 6, 7, 1600)
    equal(#waiting, 1, "P3 just started loading")
    waiting = M.loadingStep(state, 6, 7, 3100)
    equal(M.loadingText("zh", waiting, 0), "在等 P2、P3 载入…", "several seats")
    -- Upstream removes seat 1 after 60 s (gone from both masks).
    local gone, timedOut
    waiting, gone, timedOut = M.loadingStep(state, 4, 5, 60000)
    equal(M.loadingText("zh", waiting, 0), "在等 P3 载入…", "P3 still loading")
    equal(
        M.loadingGoneText("zh", gone, timedOut, 0),
        "P2 载入超时，已离开这局",
        "P2 removed after the timeout"
    )
    equal(
        M.loadingGoneText("en", gone, timedOut, 0),
        "P2 took too long to load and left the run",
        "English"
    )
    _, gone = M.loadingStep(state, 0, 5, 64999)
    equal(#gone, 1, "shown for 5 s")
    _, gone = M.loadingStep(state, 0, 5, 65000)
    equal(#gone, 0, "then gone")
    -- P3 loaded (left the loading mask, still connected): nothing; disconnecting later is not
    -- a loading failure.
    waiting, gone = M.loadingStep(state, 0, 5, 65100)
    expect(#waiting == 0 and #gone == 0, "loaded")
    _, gone = M.loadingStep(state, 0, 1, 67000)
    equal(#gone, 0, "left long after loading: not a loading failure")
    -- A seat that drops out of the connected mask a poll after the loading mask: gone, not timed
    -- out (it loaded for 2 s).
    state = {}
    M.loadingStep(state, 2, 3, 0)
    M.loadingStep(state, 0, 3, 2000)
    _, gone, timedOut = M.loadingStep(state, 0, 1, 2033)
    equal(
        M.loadingGoneText("zh", gone, timedOut, 0),
        "P2 没能载入，已离开这局",
        "left while loading"
    )
    equal(M.loadingText("zh", {}, 0), nil, "nobody to wait for")
    equal(M.loadingGoneText("zh", {}, false, 0), nil, "nobody left")
end

-- session_guard's reason is the one this module recognises.
do
    local M = load({ ui = true })
    _G._IsaacLan.netfix.enabled = function()
        return false
    end
    local guard = assert(loadfile(directory .. "/session_guard.lua"))()
    equal(
        M.GUARD_FAILURE,
        "Game initialization failed: " .. guard.REASON,
        "session_guard's reason after bridgeFailure's prefix"
    )
end

-- Exercise a real sequence of renders with poll status (no nowMs field).
do
    local now, calls, copied = 100, 0, nil
    local code, paths = "ABCDEFGHIJKLM", '{"10":{"Mode":"probing"},"2":{"Mode":"direct-public"}}'
    _G.KColor = function()
        return {}
    end
    local M = load({ ui = true }, function()
        Isaac.GetTime = function()
            return now
        end
        _IsaacLan.net_roomcode = function()
            return true
        end
        _IsaacLan.net_roomcode_info = function()
            calls = calls + 1
            return code, paths
        end
        _IsaacLan.menu_copy_roomcode = function(value)
            copied = value
            return true
        end
        _IsaacLanModules["netfix/online_entry"] =
            assert(loadfile(directory .. "/online_entry.lua"))()
    end)
    local ui = { page = "lan", ip = "127.0.0.1" }
    local lines = {}
    local function text(value, _, y)
        lines[y] = value
    end
    local function frame(phase)
        world.status = { phase = phase, transport = "roomcode", players = 2, hosting = 0 }
        M.layout(ui, world.status, {}, 89, 23, "")
        M.draw(text, menuLocale(false, "zh"), ui, {}, {}, nil, text)
    end
    _IsaacLan.net_join("127.0.0.1", 31710)
    _IsaacLan.net_roomcode(code, 0)
    frame(1)
    equal(lines[96], "正在用房间码加入…", "connecting never reuses the last IP")
    frame(2)
    equal(lines[237], "房间码：" .. code, "first frame gets the code")
    equal(lines[250], "探测中 P10  直连 P2", "two-digit player route")
    now = 599
    frame(2)
    equal(calls, 1, "throttle in the same lobby")
    now, paths = 600, '{"10":{"Mode":"direct-lan"},"2":{"Mode":"direct-public"}}'
    frame(2)
    equal(lines[250], "直连 P2 P10", "live change and numeric order")
    now, paths =
        1200, '{"2":{"Mode":"relay-udp"},"3":{"Mode":"direct-lan"},"4":{"Mode":"relay-tls"}}'
    frame(2)
    equal(lines[250], "直连 P3  中继 P2 P4", "relay is not direct")
    now, paths = 1800, '{"2":{"Mode":"direct-lan"},"4":{"Mode":"direct-public"}}'
    frame(2)
    equal(lines[250], "直连 P2 P4", "switch back to direct")
    now, paths = 2400, '{"4":{"Mode":"relay-tls"},"2":{"Mode":"direct-public"}}'
    world.status = {
        phase = 2,
        transport = "roomcode",
        players = 3,
        hosting = 1,
        roomPeer0 = 0,
        roomPeer1 = 4,
        roomPeer2 = 2,
    }
    M.layout(ui, world.status, {}, 89, 23, "")
    M.draw(text, menuLocale(false, "zh"), ui, {}, {}, nil, text)
    equal(lines[250], "直连 P3  中继 P2", "transport IDs are not seats")
    local tab = M.partyRows(
        { players = 2, connected = 3, character0 = 0, character1 = 1 },
        0,
        function()
            return "Test"
        end,
        function()
            return ""
        end,
        function(s)
            return #s
        end,
        { [2] = "relay" },
        "zh"
    )
    equal(tab[1].name, "Test", "host has no invented route to itself")
    equal(tab[2].name, "Test  中继", "Tab shows relay")
    equal(#world.saved, 0, "code lobby never saves an earlier IP")
    world.status = { phase = 4, error = "Peer left the session", transport = "roomcode" }
    local owned, labels, rows, _, commands = rowsOf(M, "lan", world.status)
    expect(owned and labels == "重试此码|修改房间码|返回", "offer code-specific actions")
    rows[1].action()
    equal(commands[1], "room_join 0:" .. code, "retry uses this code only")
    rows[2].action()
    equal(_IsaacLanModules["netfix/online_entry"].getState().modal, "room_code", "edit this code")
    now, code = 700, "ZYXWVUTSRQPON"
    _IsaacLan.net_roomcode("", 0)
    frame(2)
    equal(lines[237], "房间码：" .. code, "second lobby bypasses the previous throttle")
    M.copyCodeRow(function(_, action)
        action()
    end, ui)
    equal(copied, code, "copy only the current invite")
    equal(
        M.countdownText("zh", 1, 5, { players = 10 }, 0),
        "5 秒后开局・等 10 人",
        "short countdown"
    )
    local name, ping = M.compactSeat(9, 9, { ping9 = 187 }, "Isaac")
    equal(name, "你・P10  Isaac", "compact roster identifies the local player")
    equal(ping, "187 ms", "compact roster preserves high ping")
    local _, leaving = rowsOf(M, "netfixLeave", { phase = 2, hosting = 1 })
    equal(leaving, "留在房间|解散房间", "host sees the consequence before confirming")
    local tenRows = { 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 }
    local top, gap = M.layout(ui, world.status, tenRows, 82, 17, "")
    expect(top + 9 * gap <= 222, "the last action stays above the room code")
end

do
    _G.KColor = function()
        return {}
    end
    local M = load({ ui = true }, function()
        _IsaacLan.netfix.online_file = function(key)
            return key == "prefs" and "lang=en\nping=1\n" or ""
        end
        _IsaacLan.net_roomcode = function()
            return false
        end
        _IsaacLanModules["netfix/online_entry"] =
            assert(loadfile(directory .. "/online_entry.lua"))()
    end)
    equal(M.lang(), "en", "HUD follows the manual override")
    equal(M.locale(menuLocale, "zh")("开始游戏"), "Start", "lobby follows the override")
    local ok, reason = _IsaacLan.net_roomcode("", 0)
    expect(
        not ok and reason == "Could not create a room code",
        "native rejection has localized feedback"
    )
end

-- Character tags and hold-to-show list, driven through the actual overlay.
do
    local M = load({ ui = true })
    _IsaacLanModules["presentation/chat_layout"] =
        assert(loadfile(bridge .. "/presentation/chat_layout.lua"))()
    local now, tab, action, reads = 0, false, false, 0
    local names, tags, faces, bars, sheet
    local map = { left = 270, top = 0, right = 479, bottom = 115, alpha = 1 }
    local function no()
        return false
    end
    local function zero()
        return 0
    end
    _G._IsaacLanChatBusy = no
    _G.Input = {
        IsActionPressed = function()
            return action
        end,
        IsButtonPressed = function()
            return tab
        end,
    }
    _G.ButtonAction, _G.Keyboard = { ACTION_MAP = 1 }, { KEY_TAB = 9 }
    _G.KColor = function(r, g, b, a)
        return { Red = r, Green = g, Blue = b, Alpha = a }
    end
    _G.Color = KColor
    _G.Vector = function(x, y)
        return { X = x, Y = y }
    end
    _G.Game = function()
        return {
            IsPaused = no,
            GetRoom = function()
                return {
                    IsMirrorWorld = function()
                        return true
                    end,
                }
            end,
            GetLevel = function()
                return { GetStage = zero, GetStageType = zero }
            end,
        }
    end
    _G.Sprite = function()
        return {
            Load = function(self, path)
                self.path = path
            end,
            SetFrame = function(self, _, value)
                self.frame = value
            end,
            RenderLayer = function(self)
                equal(self.path, "gfx/ui/coop menu.anm2", "game's co-op icon")
                faces[#faces + 1] = self.frame
            end,
            Render = function(self, at)
                if self.path:find("seedunlockpaper", 1, true) then
                    sheet = at
                else
                    bars[#bars + 1] = self.Color.Alpha
                end
            end,
        }
    end
    local font = {
        GetStringWidthUTF8 = function(_, value)
            return utf8.len(value) * 5
        end,
        DrawStringUTF8 = function(_, value)
            names[#names + 1] = value
        end,
        DrawStringScaledUTF8 = function(_, value, x, y, scale, _, color)
            if scale < 1 and color.Alpha == 1 then
                tags[value] = { x = x, y = y }
            end
        end,
    }
    Isaac.GetTime = function()
        return now
    end
    Isaac.GetScreenHeight = function()
        return 270
    end
    Isaac.GetScreenWidth = function()
        return 480
    end
    Isaac.WorldToScreen = function(point)
        return point
    end
    Isaac.GetPlayer = function(index)
        return {
            IsDead = no,
            IsCoopGhost = no,
            ControllerIndex = index,
            Visible = index ~= 3,
            Position = Vector(90, 180),
            SpriteScale = Vector(1, 1),
        }
    end
    _IsaacLan.presentation_minimap = function()
        return { map }
    end
    _IsaacLan.api_with_local_view = function(render)
        render()
    end
    _IsaacLan.menu_player_name = function(seat)
        reads = reads + 1
        return seat == 1 and string.rep("队友", 15) or ""
    end
    local heads, positions = {}, {}
    _IsaacLan.rooms_heads = function()
        return heads
    end
    world.hidden = 1
    world.status = {
        phase = 3,
        prepared = true,
        players = 10,
        connected = 1023,
        slot = 1,
        positions = positions,
        runId = "run",
        network1 = 59,
        network2 = -1,
    }
    for seat = 0, 9 do
        heads[tostring(seat)] = seat
        positions[tostring(seat)] =
            { index = seat > 4 and 9 or 1, dimension = seat == 4 and 2 or 0 }
        world.status["character" .. seat] = seat
    end
    local function render(t)
        names, tags, faces, bars, sheet, now = {}, {}, {}, {}, nil, t
        M.overlay(no, Vector(0, 0), { [10] = font }, function(id)
            return "char" .. id
        end)
        for _, line in ipairs(world.log) do
            expect(not line:find("NETFIX_UI ERROR", 1, true), line)
        end
    end
    tab = true
    render(10)
    expect(tags.P1 and tags.P1.x > 380 and tags.P2, "mirrored heads use shown numbers")
    expect(tags.P1.x ~= tags.P2.x or tags.P1.y ~= tags.P2.y, "stacked players' labels separate")
    expect(
        not tags.P3 and not tags.P4 and not tags.P5,
        "hidden body, other dimension and other room have no tags"
    )
    render(259)
    equal(reads, 0, "short tap does not request cached names")
    render(260)
    equal(reads, 9, "hidden server skipped")
    equal(#faces, 9, "one visible head per seat")
    equal(faces[1], 2, "first player after the hidden server is Magdalene")
    equal(names[1], string.rep("队友", 7) .. "队…", "truncate at a UTF-8 boundary")
    equal(names[2], "char2", "no display name uses a public character label")
    equal(#bars, 36, "four signal positions per visible seat")
    expect(bars[4] == 1 and bars[5] < 1 and bars[8] < 1, "unknown WAN is grey, not a made-up ping")
    expect(sheet.X + 83 < map.left, "sheet stays left of the enlarged minimap")
    render(500)
    equal(reads, 9, "render frames do not repeatedly query names")
    render(1260)
    equal(reads, 18, "held list refreshes once per second")
    tab = false
    render(1261)
    equal(#names, 0, "release hides the list immediately")
    _G._IsaacLanChatBusy, tab = function()
        return true
    end, true
    render(1300)
    render(1800)
    equal(#names, 0, "chat completion does not open the roster")
    _G._IsaacLanChatBusy, tab, action, world.hidden = no, false, true, 0
    render(1900)
    render(2150)
    equal(#faces, 10, "bound map action supports all ten seats")
    world.status.connected = 2
    render(2151)
    expect(not next(tags) and #names == 0, "solo play draws neither labels nor the roster")
    equal(M.headFrame(19), M.headFrame(20), "Jacob and Esau share the co-op head")
    equal(M.headFrame(21), 21, "tainted co-op head")
    equal(M.headFrame(999), 0, "unknown characters use the game's random portrait")
    for ms, expected in pairs({
        [-1] = 0,
        [0] = 4,
        [60] = 4,
        [61] = 3,
        [120] = 3,
        [121] = 2,
        [200] = 2,
        [201] = 1,
    }) do
        equal(M.wanBars(ms), expected, "WAN bars at " .. ms .. " ms")
    end
end

-- Switch off: nothing is defined, net_join and net_steam are not wrapped.
do
    local original, steam
    load({ channel = true }, function()
        original, steam = _G._IsaacLan.net_join, _G._IsaacLan.net_steam
    end)
    expect(rawget(_G, "_NetfixUi") == nil, "switch off: no global")
    expect(_G._IsaacLan.net_join == original, "switch off: net_join untouched")
    expect(_G._IsaacLan.net_steam == steam, "switch off: net_steam untouched")
    load({ ui = true }, function()
        original, steam = _G._IsaacLan.net_join, _G._IsaacLan.net_steam
    end)
    expect(rawget(_G, "_NetfixUi") ~= nil, "switch on: global")
    expect(_G._IsaacLan.net_join ~= original, "switch on: net_join wrapped")
    expect(_G._IsaacLan.net_steam ~= steam, "switch on: net_steam wrapped")
end

if failures > 0 then
    io.stderr:write(failures .. " failure(s)\n")
    os.exit(1)
end
print("ui_test: OK")
