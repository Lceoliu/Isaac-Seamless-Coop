-- Isaac-native parchment entry for Seamless Coop Online Play.
-- Views: "home" -> "friends" | "servers" | "more", plus unstretched paper modals.
-- Note: Isaac's bitmap fonts lack U+00B7, so separators use U+30FB ("・").

local M = {}

local Key = {
    tab = 9,
    enter = 13,
    space = 32,
    left = 37,
    up = 38,
    right = 39,
    down = 40,
    del = 81, -- Q
    shoulder = 69, -- menuRightShoulder, shared with the character swap binding
}

local INK = KColor(0.21, 0.16, 0.14, 1)
local INK_MUTED = KColor(0.46, 0.39, 0.35, 1)
local INK_GOOD = KColor(0.20, 0.44, 0.22, 1)
local INK_WARN = KColor(0.56, 0.34, 0.16, 1)
local INK_ERR = KColor(0.58, 0.17, 0.15, 1)
local INK_DIM = KColor(0.58, 0.52, 0.48, 0.72)

local LIST_VISIBLE = 4

local state = {
    loaded = false,
    view = "home", -- "home" | "friends" | "servers" | "roomcode" | "more"
    col = 1, -- 1 = primary/left column, 2 = right list column
    sel = 1,
    listSel = 1,
    scroll = 0,
    modal = nil, -- direct / add_server / remove_server / room_code / code_pad / mods
    modalSel = 1,
    editing = nil, -- active native text field, including keyboard input on the pad
    address = "",
    serverName = "",
    errorText = "",
    lang = "auto",
    ping = true,
    servers = {},
    mods = {},
    modsEnabled = false,
}

local paperSprite

local function native()
    return _G._IsaacLan or {}
end

local function netfixCfg()
    local n = native()
    return n.netfix or {}
end

local function trim(v)
    return tostring(v or ""):match("^%s*(.-)%s*$")
end

local function splitLines(raw)
    local out = {}
    for line in tostring(raw or ""):gmatch("[^\r\n]+") do
        local s = trim(line)
        if s ~= "" then
            out[#out + 1] = s
        end
    end
    return out
end

local function tr(zh, en)
    return M.language() == "en" and en or zh
end

local function ensureLoaded()
    if state.loaded then
        return
    end
    state.loaded = true
    local cfg = netfixCfg()
    if not cfg.online_file then
        return
    end
    if cfg.last_server then
        state.lastAddr, state.lastName = cfg.last_server()
    end
    local prefs = cfg.online_file("prefs")
    for _, line in ipairs(splitLines(prefs)) do
        local k, v = line:match("^([^=]+)=(.*)$")
        if k == "lang" and (v == "zh" or v == "en") then
            state.lang = v
        elseif k == "ping" then
            state.ping = (v ~= "0")
        end
    end
    local servers = {}
    for _, line in ipairs(splitLines(cfg.online_file("servers"))) do
        local a, b, mode = line:match("^([^\t]*)\t([^\t]*)\t?(.*)$")
        local addr, name
        if b and (mode ~= "" or b:match(":%d+$")) then
            name, addr = a, b -- released format: name, address, mode
        elseif b then
            addr, name = a, b -- two-column address-first preview
        else
            addr, name = line:match("^(.-)|(.*)$")
            addr = addr or line
        end
        servers[#servers + 1] = { address = trim(addr), name = trim(name), mode = mode or "" }
    end
    state.servers = servers
end

function M.language(gameLanguage)
    ensureLoaded()
    if state.lang ~= "auto" then
        return state.lang
    end
    local language = gameLanguage or (Options and Options.Language)
    return language == "zh" and "zh" or "en"
end

local function savePrefs()
    local cfg = netfixCfg()
    if not cfg.online_file then
        return
    end
    cfg.online_file(
        "prefs",
        "lang=" .. state.lang .. "\nping=" .. (state.ping and "1" or "0") .. "\n"
    )
end

local function saveServers()
    local cfg = netfixCfg()
    if not cfg.online_file then
        return
    end
    local lines = {}
    for _, srv in ipairs(state.servers) do
        lines[#lines + 1] = table.concat(
            { srv.name ~= "" and srv.name or srv.address, srv.address, srv.mode or "" },
            "\t"
        )
    end
    cfg.online_file("servers", table.concat(lines, "\n"))
end

local function endText()
    state.editing = nil
    local n = native()
    if n.menu_text_end then
        n.menu_text_end()
    end
end

local function beginText(field, value)
    state.editing = field
    local n = native()
    if n.menu_text_begin then
        n.menu_text_begin(
            value or "",
            field == "room_code" and "room_code" or field == "add_name" and "label" or "ip"
        )
    end
end

local function iceEnabled()
    local cfg = netfixCfg()
    return cfg.enabled and cfg.enabled("steam_ice") == true
end

function M.routingHint(status)
    ensureLoaded()
    status = status or {}
    if not status.steamAvailable then
        return tr("Steam 未连接・可用服务器直连", "Steam offline・Direct IP available"),
            INK_ERR
    end
    if iceEnabled() then
        return tr("优先直连・自动中继", "Direct first・Auto relay"), INK_GOOD
    end
    return tr("遵循 Steam 网络设置", "Use Steam network settings"), INK_MUTED
end

function M.sortRooms(rooms)
    local out = {}
    for i, room in ipairs(rooms or {}) do
        out[i] = room
    end
    table.sort(out, function(a, b)
        local af = a.friendHost and 1 or 0
        local bf = b.friendHost and 1 or 0
        if af ~= bf then
            return af > bf
        end
        local aj = (not a.limit or (a.players or 1) < a.limit) and 1 or 0
        local bj = (not b.limit or (b.players or 1) < b.limit) and 1 or 0
        if aj ~= bj then
            return aj > bj
        end
        local ap = type(a.pingMs) == "number" and a.pingMs or math.huge
        local bp = type(b.pingMs) == "number" and b.pingMs or math.huge
        if ap ~= bp then
            return ap < bp
        end
        local an = tostring(a.name or a.id or "")
        local bn = tostring(b.name or b.id or "")
        if an ~= bn then
            return an < bn
        end
        return tostring(a.id or "") < tostring(b.id or "")
    end)
    return out
end

function M.open()
    local known = state.loaded
    ensureLoaded()
    if known and netfixCfg().last_server then
        state.lastAddr, state.lastName = netfixCfg().last_server()
    end
    endText()
    state.view = "home"
    state.col = 1
    state.sel = 1
    state.listSel = 1
    state.roomId = nil
    state.scroll = 0
    state.modal = nil
    state.modalSel = 1
    state.pad = false
    state.errorText = ""
end

function M.back()
    ensureLoaded()
    if state.modal then
        endText()
        state.modal = nil
        state.errorText = ""
        return true
    end
    if state.view ~= "home" then
        endText()
        state.view = "home"
        state.col = 1
        state.sel = 1
        state.listSel = 1
        state.scroll = 0
        state.errorText = ""
        return true
    end
    return false
end

function M.showPing()
    ensureLoaded()
    return state.ping
end

function M.getState()
    ensureLoaded()
    return {
        view = state.view,
        col = state.col,
        sel = state.sel,
        listSel = state.listSel,
        modal = state.modal,
        lang = state.lang,
        ping = state.ping,
    }
end

local function centeredText(assets, textFn, value, x, y, size, color, maxWidth)
    local font = assets and assets[size or 12]
    local str = tostring(value or "")
    local w = font and font.GetStringWidthUTF8 and font:GetStringWidthUTF8(str) or (#str * 6)
    if maxWidth and w > maxWidth then
        w = maxWidth
    end
    textFn(str, x - w / 2, y, size, color, maxWidth)
end

local function runCommand(action, value)
    local ok, reason = pcall(_IsaacLanCommand, action, value)
    state.errorText = ok and "" or tostring(reason):gsub("^.-:%d+: ", "")
    return ok
end

local function connectEndpoint(ui, endpoint, address)
    local host, port = endpoint.parse(trim(address))
    if not host then
        state.errorText = tr(
            "地址格式无效，例：127.0.0.1:10999",
            "Invalid address, e.g. 127.0.0.1:10999"
        )
        return false
    end
    if not runCommand("join", endpoint.format(host, port)) then
        return false
    end
    local n = native()
    if n.menu_connection_save then
        n.menu_connection_save(host, port)
    end
    ui.ip = host
    ui.port = tostring(port)
    endText()
    state.modal = nil
    state.errorText = ""
    ui.page = "lan"
    return true
end

local function serverRows()
    local rows = {}
    local seen = {}
    for i, srv in ipairs(state.servers) do
        seen[srv.address] = true
        rows[#rows + 1] = {
            address = srv.address,
            name = (srv.name and srv.name ~= "") and srv.name or srv.address,
            savedIndex = i,
            recent = false,
        }
    end
    if state.lastAddr then
        local lastAddr, lastName = state.lastAddr, state.lastName
        if lastAddr and lastAddr ~= "" and not seen[lastAddr] then
            rows[#rows + 1] = {
                address = lastAddr,
                name = (lastName and lastName ~= "") and lastName or lastAddr,
                recent = true,
            }
        end
    end
    return rows
end

local function drawPaperModal(origin)
    if not _G.Sprite or not _G.Vector then
        return
    end
    if not paperSprite then
        local s = Sprite()
        s:Load("gfx/ui/main menu/seedunlockpaper.anm2", true)
        s:SetFrame("Idle", 0)
        paperSprite = s
    end
    paperSprite.Scale = Vector(1, 1)
    paperSprite:Render(origin + Vector(240, 135))
end

local function clampSelection(count, sel)
    if count <= 0 then
        return 1
    end
    if sel < 1 then
        return count
    end
    if sel > count then
        return 1
    end
    return sel
end

local function adjustScroll(sel, scroll, count)
    if count <= LIST_VISIBLE then
        return 0
    end
    if sel - 1 < scroll then
        scroll = sel - 1
    elseif sel > scroll + LIST_VISIBLE then
        scroll = sel - LIST_VISIBLE
    end
    local maxScroll = count - LIST_VISIBLE
    if scroll > maxScroll then
        scroll = maxScroll
    end
    if scroll < 0 then
        scroll = 0
    end
    return scroll
end

local function openView(viewName, status)
    endText()
    state.view = viewName
    state.col = 1
    state.sel = 1
    state.listSel = 1
    state.roomId = nil
    state.scroll = 0
    state.errorText = ""
    if viewName == "more" then
        state.mods, state.modsEnabled = netfixCfg().online_mods()
    end
    if viewName == "friends" and status and status.steamAvailable and not status.steamBusy then
        runCommand("steam_browse")
    end
end

local function editCode(code, pad)
    state.pad = pad
    state.modal, state.modalSel = pad and "code_pad" or "room_code", 1
    state.roomCode, state.errorText = code, ""
    beginText("room_code", code)
end

function M.returnToCode(code, edit)
    local pad = state.pad
    M.open()
    openView("roomcode")
    state.sel = code == "" and 1 or pad and 3 or 2
    if edit then
        editCode(code, pad)
    end
end

local function renderActionList(
    rows,
    startY,
    gap,
    labelX,
    pointerX,
    maxWidth,
    active,
    assets,
    origin,
    text,
    hit,
    key,
    clicked,
    moved,
    onFocus
)
    if active then
        state.sel = clampSelection(#rows, state.sel)
        if key == Key.up then
            state.sel = clampSelection(#rows, state.sel - 1)
        elseif key == Key.down then
            state.sel = clampSelection(#rows, state.sel + 1)
        end
    end
    local activated = nil
    for i, row in ipairs(rows) do
        local y = startY + (i - 1) * gap
        local enabled = row.enabled ~= false
        if moved and hit(labelX - 14, y - 2, maxWidth + 20, gap - 2) then
            if onFocus then
                onFocus()
            end
            state.sel = i
        end
        if active and state.sel == i then
            assets.pointer(origin, pointerX, y + 5)
        end
        local col = enabled and (row.color or INK) or INK_DIM
        text(row.label, labelX, y, 12, col, maxWidth)
        local hitRow = clicked and hit(labelX - 14, y - 2, maxWidth + 20, gap - 2)
        local keyRow = not clicked
            and active
            and state.sel == i
            and (key == Key.enter or key == Key.space)
        if enabled and (hitRow or keyRow) then
            if onFocus then
                onFocus()
            end
            state.sel = i
            activated = row.action
        end
    end
    if activated then
        activated()
    end
end

local function drawFormItems(items, assets, origin, text, hit, key, clicked, moved)
    local firstButton = #items - 1
    local sel = state.modalSel
    if key == Key.up then
        sel = sel - 1
    elseif key == Key.down then
        sel = sel + 1
    elseif sel >= firstButton and key == Key.left then
        sel = firstButton
    elseif sel >= firstButton and key == Key.right then
        sel = #items
    end
    sel = clampSelection(#items, sel)
    if sel ~= state.modalSel and state.editing then
        endText()
    end
    state.modalSel = sel
    for i, item in ipairs(items) do
        local button = i >= firstButton
        local x = button and (i == firstButton and 184 or 261) or 164
        local y = button and 150 or item.y
        local width = button and 65 or 164
        local over = hit(x - 14, y - 2, width + 10, 18)
        if (moved or clicked) and over then
            if state.modalSel ~= i and state.editing then
                endText()
            end
            state.modalSel = i
        end
        if state.modalSel == i then
            assets.pointer(origin, x - 12, y + 4)
        end
        text(item.label, x, y, 12, item.color or INK, width)
        if
            (clicked and over)
            or (not clicked and state.modalSel == i and (key == Key.enter or key == Key.space))
        then
            item.action()
            return
        end
    end
end

local CODE_LENGTH = 13
local CODE_KEYS = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"
local function joinCode(ui)
    if #state.roomCode ~= CODE_LENGTH or not state.roomCode:match("^[A-Z2-7]+$") then
        state.errorText = tr("请输入 13 位房间码（A-Z、2-7）", "13 characters: A-Z, 2-7")
    elseif runCommand("room_join", "0:" .. state.roomCode) then
        endText()
        state.modal, ui.page = nil, "lan"
    end
end

-- The room-code editor captures keyboard text while controller actions navigate the grid.
local function codePad(ui, assets, origin, text, hit, key, clicked, moved)
    assets.panel(origin, true)
    centeredText(assets, text, tr("输入房间码", "Room Code"), 238, 53, 16, INK, 158)
    centeredText(
        assets,
        text,
        state.roomCode .. string.rep("_", CODE_LENGTH - #state.roomCode),
        238,
        78,
        12,
        INK_GOOD,
        158
    )
    local columns, count = 8, #CODE_KEYS
    local erase, join, cancel = count + 1, count + 2, count + 3
    local sel = state.modalSel
    if key == Key.left or key == Key.right then
        local row = (sel - 1) // columns * columns
        local width = sel > count and 3 or columns
        sel = row + (sel - row - 1 + (key == Key.left and -1 or 1)) % width + 1
    elseif key == Key.up then
        if sel > count then
            sel = count - columns + 1 + (sel - erase) * 3
        elseif sel <= columns then
            sel = erase + (sel - 1) // 3
        else
            sel = sel - columns
        end
    elseif key == Key.down then
        if sel > count then
            sel = 1 + (sel - erase) * 3
        elseif sel > count - columns then
            sel = erase + (sel - count + columns - 1) // 3
        else
            sel = sel + columns
        end
    end
    local actions = { tr("退格", "Erase"), tr("加入", "Join"), tr("取消", "Back") }
    for i = 1, cancel do
        local button = i > count
        local x = button and 184 + (i - erase) * 54 or 172 + (i - 1) % columns * 19
        local y = button and 181 or 101 + (i - 1) // columns * 18
        local over = hit(x - (button and 26 or 9), y - 2, button and 52 or 18, 17)
        if over and (clicked or moved) then
            sel = i
        end
        local label = button and actions[i - count] or CODE_KEYS:sub(i, i)
        local alias = label == "I" and "I/1" or label == "O" and "O/0"
        local color = i == join and #state.roomCode < CODE_LENGTH and INK_DIM or INK
        centeredText(
            assets,
            text,
            alias or label,
            x,
            y,
            alias and 10 or 12,
            sel == i and INK_GOOD or color,
            button and 42 or alias and 18 or 12
        )
        if sel == i then
            assets.pointer(origin, x - (button and 23 or 9), y + 5)
            if (clicked and over) or (not clicked and key == Key.enter) then
                state.errorText = ""
                if i == cancel then
                    M.back()
                elseif i == erase then
                    state.roomCode = state.roomCode:sub(1, -2)
                elseif i == join then
                    joinCode(ui)
                elseif #state.roomCode < CODE_LENGTH then
                    state.roomCode = state.roomCode .. label
                    if #state.roomCode == CODE_LENGTH then
                        sel = join
                    end
                end
                if not button or i == erase then
                    beginText("room_code", state.roomCode)
                end
                state.modalSel = sel
                return
            end
        end
    end
    state.modalSel = sel
    if state.errorText ~= "" then
        centeredText(assets, text, state.errorText, 238, 204, 10, INK_ERR, 154)
    else
        centeredText(assets, text, tr("Ctrl+V 粘贴", "Ctrl+V to paste"), 238, 204, 10, INK, 154)
    end
end

local function renderModal(ui, assets, origin, text, hit, key, clicked, moved, typed, endpoint)
    if state.editing == "room_code" and typed ~= nil then
        local code = typed:upper():gsub("[%s%-]", ""):gsub("1", "I"):gsub("0", "O")
        if code ~= state.roomCode then
            if state.modal == "code_pad" then
                editCode(code, false)
            else
                state.roomCode, state.errorText = code, ""
            end
        end
    end
    if state.modal == "code_pad" then
        codePad(ui, assets, origin, text, hit, key, clicked, moved)
        return true
    end
    drawPaperModal(origin)
    if state.modal == "remove_server" then
        local server = state.servers[state.removeIndex]
        centeredText(assets, text, tr("移除收藏？", "Remove server?"), 240, 84, 16, INK, 172)
        centeredText(
            assets,
            text,
            server.name ~= "" and server.name or server.address,
            240,
            112,
            12,
            INK,
            172
        )
        drawFormItems({
            { label = tr("取消", "Cancel"), action = M.back },
            {
                label = tr("移除", "Remove"),
                color = INK_ERR,
                action = function()
                    table.remove(state.servers, state.removeIndex)
                    saveServers()
                    state.listSel = math.max(1, math.min(state.listSel, #state.servers))
                    M.back()
                end,
            },
        }, assets, origin, text, hit, key, clicked, moved)
        return true
    end
    if state.modal == "room_code" then
        local function join()
            joinCode(ui)
        end
        if state.editing and key == Key.enter and not clicked then
            join()
            key = 0
            if not state.modal then
                return true
            end
        end
        centeredText(assets, text, tr("输入房间码", "Room Code"), 240, 84, 16, INK, 176)
        local items = {
            {
                y = 110,
                label = state.roomCode ~= "" and state.roomCode
                    or tr("输入或粘贴", "Type or paste"),
                action = function()
                    beginText("room_code", state.roomCode)
                end,
            },
            { label = tr("加入", "Join"), action = join },
            { label = tr("取消", "Cancel"), action = M.back },
        }
        if state.errorText ~= "" then
            centeredText(assets, text, state.errorText, 240, 131, 10, INK_ERR, 175)
        end
        drawFormItems(items, assets, origin, text, hit, key, clicked, moved and not state.editing)
        return true
    end
    if state.editing == "direct" and typed ~= nil then
        if state.address ~= typed then
            state.errorText = ""
        end
        state.address = typed
    elseif state.editing == "add_addr" and typed ~= nil then
        if state.address ~= typed then
            state.errorText = ""
        end
        state.address = typed
    elseif state.editing == "add_name" and typed ~= nil then
        state.serverName = typed
    end

    if state.editing and key == Key.enter and not clicked then
        if state.editing == "direct" then
            connectEndpoint(ui, endpoint, state.address)
        else
            state.modalSel = state.editing == "add_addr" and 2 or 3
            endText()
        end
        key = 0
        if not state.modal then
            return true
        end
    end
    if state.modal == "direct" then
        centeredText(
            assets,
            text,
            tr("输入服务器地址", "Direct Connect"),
            240,
            84,
            16,
            INK,
            176
        )
        local items = {
            {
                y = 112,
                label = (state.address ~= "" and state.address or tr(
                    "例：127.0.0.1:10999",
                    "e.g. 127.0.0.1:10999"
                )),
                color = state.address ~= "" and INK or INK_MUTED,
                action = function()
                    beginText("direct", state.address)
                end,
            },
            {
                label = tr("连接", "Connect"),
                action = function()
                    connectEndpoint(ui, endpoint, state.address)
                end,
            },
            {
                label = tr("取消", "Cancel"),
                action = function()
                    M.back()
                end,
            },
        }
        if state.errorText ~= "" then
            centeredText(assets, text, state.errorText, 240, 130, 10, INK_ERR, 180)
        else
            centeredText(
                assets,
                text,
                state.editing
                        and tr("直接输入地址后按回车", "Type address then press Enter")
                    or tr("选中首行可输入或粘贴地址", "Select line above to edit"),
                240,
                130,
                10,
                INK_MUTED,
                180
            )
        end
        drawFormItems(items, assets, origin, text, hit, key, clicked, moved)
        return true
    end

    if state.modal == "add_server" then
        centeredText(
            assets,
            text,
            tr("收藏常驻服务器", "Save Server"),
            240,
            82,
            16,
            INK,
            176
        )
        local items = {
            {
                y = 102,
                label = tr("地址：", "Addr: ") .. (state.address ~= "" and state.address or tr(
                    "点此输入",
                    "Click to type"
                )),
                color = state.address ~= "" and INK or INK_MUTED,
                action = function()
                    beginText("add_addr", state.address)
                end,
            },
            {
                y = 119,
                label = tr("备注：", "Name: ")
                    .. (state.serverName ~= "" and state.serverName or tr("可选", "Optional")),
                color = state.serverName ~= "" and INK or INK_MUTED,
                action = function()
                    beginText("add_name", state.serverName)
                end,
            },
            {
                label = tr("保存", "Save"),
                action = function()
                    local host, port = endpoint.parse(trim(state.address))
                    if not host then
                        state.errorText = tr("地址格式无效", "Invalid address")
                        return
                    end
                    local formatted = endpoint.format(host, port)
                    state.servers[#state.servers + 1] = {
                        address = formatted,
                        name = trim(state.serverName),
                    }
                    saveServers()
                    endText()
                    state.modal = nil
                    state.errorText = ""
                end,
            },
            {
                label = tr("取消", "Cancel"),
                action = function()
                    M.back()
                end,
            },
        }
        if state.errorText ~= "" then
            centeredText(assets, text, state.errorText, 240, 137, 10, INK_ERR, 180)
        end
        drawFormItems(items, assets, origin, text, hit, key, clicked, moved)
        return true
    end

    if state.modal == "mods" then
        centeredText(assets, text, tr("已启用 Mod", "Enabled Mods"), 240, 82, 16, INK, 176)
        local mods, enabled = state.mods, state.modsEnabled
        if not enabled then
            centeredText(
                assets,
                text,
                tr("游戏内 Mod 总开关已关闭", "Mods globally disabled"),
                240,
                122,
                10,
                INK_WARN,
                176
            )
        elseif #mods == 0 then
            centeredText(
                assets,
                text,
                tr("当前未启用额外 Mod", "No extra mods enabled"),
                240,
                122,
                10,
                INK_MUTED,
                176
            )
        else
            local limit = math.min(#mods, 4)
            for i = 1, limit do
                local m = mods[i]
                local line = tostring(m.name or "mod")
                if m.version and m.version ~= "" then
                    line = line .. " (" .. tostring(m.version) .. ")"
                end
                text(line, 156, 102 + (i - 1) * 14, 10, INK, 168)
            end
            if #mods > limit then
                centeredText(
                    assets,
                    text,
                    tr("等共 " .. #mods .. " 个 Mod", #mods .. " mods total"),
                    240,
                    158,
                    10,
                    INK_MUTED,
                    176
                )
            end
        end
        assets.pointer(origin, 198, 175)
        centeredText(assets, text, tr("关闭", "Close"), 240, 170, 12, INK, 120)
        if clicked or key == Key.enter or key == Key.space then
            M.back()
        end
        return true
    end

    return true
end

local function renderRightList(
    rows,
    header,
    emptyTitle,
    emptyHint,
    allowDelete,
    assets,
    origin,
    text,
    hit,
    key,
    clicked,
    moved,
    onActivate,
    onDelete
)
    assets.panel(origin + Vector(240, 0), false)
    centeredText(assets, text, header, 350, 60, 16, INK, 140)
    if #rows == 0 then
        centeredText(assets, text, emptyTitle, 350, 118, 12, INK_MUTED, 144)
        centeredText(assets, text, emptyHint, 350, 136, 10, INK_MUTED, 144)
        return
    end

    state.listSel = clampSelection(#rows, state.listSel)
    local active = (state.col == 2)
    -- A refreshed Steam list may reorder between navigation and confirmation.
    -- A missing selection must never let this key press join a different room.
    if active and state.roomId then
        local current
        for i, row in ipairs(rows) do
            if row.id == state.roomId then
                current = i
                break
            end
        end
        if current then
            if current ~= state.listSel and clicked then
                clicked, key = false, 0
            end
            state.listSel = current
        else
            key, clicked = 0, false
            state.errorText =
                tr("该房间已关闭，请重新选择", "Room closed. Choose another.")
        end
    end
    if active then
        if key == Key.up then
            state.listSel = clampSelection(#rows, state.listSel - 1)
            state.errorText = ""
        elseif key == Key.down then
            state.listSel = clampSelection(#rows, state.listSel + 1)
            state.errorText = ""
        end
    end
    state.scroll = adjustScroll(state.listSel, state.scroll, #rows)
    if active then
        state.roomId = rows[state.listSel].id
    end

    local startIdx = state.scroll + 1
    local endIdx = math.min(#rows, state.scroll + LIST_VISIBLE)
    local countText = #rows > LIST_VISIBLE and (startIdx .. "–" .. endIdx .. " / " .. #rows)
        or tr("共 " .. #rows .. " 项", #rows .. " total")
    centeredText(assets, text, countText, 350, 86, 10, INK_MUTED, 140)
    local y0, gap = 107, 29
    for i = startIdx, endIdx do
        local row = rows[i]
        local slot = i - startIdx
        local y = y0 + slot * gap
        if moved and hit(276, y - 2, 149, gap - 2) then
            if state.listSel ~= i then
                state.errorText = ""
            end
            state.col = 2
            state.listSel = i
            state.roomId = row.id
        end
        if active and state.listSel == i then
            assets.pointer(origin, 274, y + 5)
        end
        local lineColor = (row.enabled == false) and INK_DIM or INK
        text(row.title, 285, y, 12, lineColor, 134)
        text(row.subtitle, 285, y + 15, 10, row.subColor or INK_MUTED, 134)
        local rowClicked = clicked and hit(276, y - 2, 149, gap - 2)
        local rowEnter = not clicked
            and active
            and state.listSel == i
            and (key == Key.enter or key == Key.space)
        if row.enabled ~= false and (rowClicked or rowEnter) then
            onActivate(row)
            return
        end
        if allowDelete and active and state.listSel == i and row.savedIndex then
            centeredText(
                assets,
                text,
                tr("Q / RB 移除收藏", "Q / RB Remove"),
                110,
                194,
                10,
                INK_WARN,
                136
            )
            if
                key == Key.del
                or key == Key.shoulder
                or (clicked and hit(42, 191, 136, 16))
                or (Input and Input.IsButtonTriggered(Keyboard.KEY_Q, 0))
            then
                onDelete(row)
                return
            end
        end
    end
end

local function renderPage(
    ui,
    status,
    assets,
    origin,
    text,
    hit,
    key,
    clicked,
    moved,
    typed,
    endpoint
)
    ensureLoaded()
    status = status or {}
    local cfg = netfixCfg()
    local n = native()

    if state.modal then
        return renderModal(ui, assets, origin, text, hit, key, clicked, moved, typed, endpoint)
    end

    local keep = true
    if state.view == "home" then
        assets.panel(origin, true)
        centeredText(assets, text, tr("线上联机", "Online Play"), 238, 53, 16, INK, 160)
        local routeText, routeColor = M.routingHint(status)
        centeredText(assets, text, routeText, 238, 78, 10, routeColor, 166)

        local rows = {}
        if state.lastAddr then
            local lastAddr, lastName = state.lastAddr, state.lastName
            if lastAddr and lastAddr ~= "" then
                local label = (lastName and lastName ~= "") and lastName or lastAddr
                rows[#rows + 1] = {
                    label = tr("继续：" .. label, "Continue: " .. label),
                    color = INK_GOOD,
                    action = function()
                        connectEndpoint(ui, endpoint, lastAddr)
                    end,
                }
            end
        end
        rows[#rows + 1] = {
            label = tr("和好友一起玩", "Play with Friends"),
            action = function()
                openView("friends", status)
            end,
        }
        rows[#rows + 1] = {
            label = tr("常驻服务器", "Servers & IP"),
            action = function()
                openView("servers", status)
            end,
        }
        rows[#rows + 1] = {
            label = tr("更多与设置", "More & Settings"),
            action = function()
                openView("more", status)
            end,
        }
        if n.net_roomcode then
            rows[#rows + 1] = {
                label = tr("房间码联机", "Room Code"),
                action = function()
                    openView("roomcode", status)
                end,
            }
        end
        rows[#rows + 1] = {
            label = tr("返回主菜单", "Back"),
            color = INK_MUTED,
            action = function()
                keep = not runCommand("close")
            end,
        }

        local gap = #rows >= 5 and 21 or 23
        local startY = #rows >= 5 and 98 or 100
        renderActionList(
            rows,
            startY,
            gap,
            175,
            163,
            140,
            true,
            assets,
            origin,
            text,
            hit,
            key,
            clicked,
            moved
        )

        local ver = (cfg.product_name or "Seamless Coop")
            .. (
                cfg.display_version
                    and cfg.display_version ~= ""
                    and (" " .. cfg.display_version)
                or ""
            )
        centeredText(assets, text, ver, 238, 208, 10, INK_MUTED, 160)
        return keep
    end

    if state.view == "roomcode" then
        assets.panel(origin, true)
        centeredText(assets, text, tr("房间码联机", "Room Code"), 238, 56, 16, INK, 158)
        local rows = {
            {
                label = tr("创建房间码", "Create invite code"),
                action = function()
                    if runCommand("room_create", "direct") then
                        ui.page = "lan"
                    end
                end,
            },
            {
                label = tr("输入或粘贴房间码", "Type or paste code"),
                action = function()
                    editCode("", false)
                end,
            },
            {
                label = tr("手柄输入房间码", "Use code pad"),
                action = function()
                    editCode("", true)
                end,
            },
            { label = tr("返回", "Back"), action = M.back },
        }
        renderActionList(
            rows,
            85,
            21,
            175,
            163,
            145,
            true,
            assets,
            origin,
            text,
            hit,
            key,
            clicked,
            moved
        )
        centeredText(
            assets,
            text,
            tr("优先直连・自动中继", "Direct first・Auto relay"),
            238,
            178,
            10,
            INK_MUTED,
            158
        )
        centeredText(
            assets,
            text,
            tr("与受邀玩家共享 IP", "Shares IP with invited players"),
            238,
            200,
            10,
            INK_MUTED,
            158
        )
        return true
    end
    if state.view == "friends" then
        assets.panel(origin, false)
        centeredText(
            assets,
            text,
            tr("和好友一起玩", "Play with Friends"),
            110,
            60,
            16,
            INK,
            146
        )
        local routeText, routeColor = M.routingHint(status)
        centeredText(assets, text, routeText, 110, 198, 10, routeColor, 150)

        local rawRooms = status.steamAvailable and n.net_steam_list and n.net_steam_list() or {}
        local sorted = M.sortRooms(rawRooms)
        local roomRows = {}
        for _, room in ipairs(sorted) do
            local joinable = (not room.limit or (room.players or 1) < room.limit)
            local prefix = room.friendHost and tr("[好友] ", "[Friend] ") or ""
            local pingText = type(room.pingMs) == "number" and (room.pingMs .. " ms")
                or tr("测速中", "pinging")
            local sub = (room.players or 1)
                .. "/"
                .. (room.limit or n.max_players)
                .. " ・ "
                .. (joinable and pingText or tr("已满", "Full"))
            if room.mode and room.mode ~= "" then
                sub = sub .. " ・ " .. tostring(room.mode)
            end
            roomRows[#roomRows + 1] = {
                id = room.id,
                title = prefix .. tostring(room.name or room.id or tr("房间", "Room")),
                subtitle = sub,
                enabled = joinable and not status.steamBusy,
                subColor = joinable
                        and (type(room.pingMs) == "number" and room.pingMs <= 80 and INK_GOOD or INK_MUTED)
                    or INK_DIM,
            }
        end

        if #roomRows == 0 then
            if state.col == 2 then
                key, clicked, state.sel = 0, false, 2
            end
            state.col = 1
            state.roomId = nil
        elseif key == Key.right or (state.col == 1 and key == Key.tab) then
            state.col = 2
            key = 0
        elseif key == Key.left or (state.col == 2 and key == Key.tab) then
            state.col = 1
            key = 0
        end

        local emptyTitle, emptyHint, refreshError
        if not status.steamAvailable then
            emptyTitle, emptyHint =
                tr("Steam 未就绪", "Steam unavailable"),
                tr("启动 Steam 后重试", "Launch Steam and retry")
        elseif status.steamBusy then
            emptyTitle, emptyHint = tr("正在刷新…", "Refreshing…"), ""
        elseif (status.steamError or "") ~= "" then
            refreshError = tr("刷新失败，请重试", "Refresh failed. Retry.")
            emptyTitle, emptyHint =
                tr("无法获取房间列表", "Could not load rooms"),
                tr("请重新刷新", "Try refreshing")
        else
            emptyTitle = tr("暂无可加入的好友房间", "No joinable rooms found")
            emptyHint = tr("可点左侧创建房间或刷新", "Create a room or refresh")
        end
        local actions = {
            {
                label = tr("创建好友房间", "Create Room"),
                enabled = status.steamAvailable == true and not status.steamBusy,
                action = function()
                    if runCommand("steam_create") then
                        ui.page = "steam"
                    end
                end,
            },
            {
                label = status.steamBusy and tr("正在刷新…", "Refreshing…")
                    or tr("刷新列表", "Refresh Rooms"),
                enabled = status.steamAvailable == true and not status.steamBusy,
                action = function()
                    runCommand("steam_browse")
                end,
            },
            {
                label = tr("返回主页", "Back"),
                color = INK_MUTED,
                action = function()
                    M.back()
                end,
            },
        }
        renderActionList(
            actions,
            90,
            24,
            49,
            37,
            138,
            state.col == 1,
            assets,
            origin,
            text,
            hit,
            key,
            clicked,
            moved,
            function()
                state.col = 1
            end
        )
        centeredText(
            assets,
            text,
            (#roomRows > 0 and refreshError)
                or tr("左右键切换列表", "Left/Right switch column"),
            110,
            180,
            10,
            INK_MUTED,
            146
        )

        renderRightList(
            roomRows,
            tr("可加入房间", "Joinable Rooms"),
            emptyTitle,
            emptyHint,
            false,
            assets,
            origin,
            text,
            hit,
            key,
            clicked,
            moved,
            function(row)
                if runCommand("steam_join", row.id) then
                    ui.page = "steam"
                end
            end
        )
        return true
    end

    if state.view == "servers" then
        assets.panel(origin, false)
        centeredText(assets, text, tr("常驻服务器", "Servers & IP"), 110, 60, 16, INK, 146)

        local entries = serverRows()
        local listRows = {}
        for _, entry in ipairs(entries) do
            local tag = entry.recent and tr("[最近] ", "[Recent] ") or ""
            listRows[#listRows + 1] = {
                address = entry.address,
                savedIndex = entry.savedIndex,
                title = tag .. entry.name,
                subtitle = entry.address,
                subColor = INK_MUTED,
            }
        end

        if #listRows == 0 then
            state.col = 1
        elseif key == Key.right or (state.col == 1 and key == Key.tab) then
            state.col = 2
            key = 0
        elseif key == Key.left or (state.col == 2 and key == Key.tab) then
            state.col = 1
            key = 0
        end

        local actions = {
            {
                label = tr("输入地址直连", "Direct Connect"),
                action = function()
                    local savedAddr, savedPort = "", ""
                    if n.menu_connection then
                        savedAddr, savedPort = n.menu_connection()
                    end
                    state.address = (savedAddr and savedAddr ~= "")
                            and (savedAddr .. ":" .. tostring(savedPort or 10999))
                        or ""
                    state.errorText = ""
                    state.modal = "direct"
                    state.modalSel = 1
                    beginText("direct", state.address)
                end,
            },
            {
                label = tr("收藏常驻服", "Add Server"),
                action = function()
                    state.address = ""
                    state.serverName = ""
                    state.errorText = ""
                    state.modal = "add_server"
                    state.modalSel = 1
                    beginText("add_addr", "")
                end,
            },
            {
                label = tr("本地建房", "Host Local"),
                action = function()
                    if runCommand("host", ui.port) then
                        ui.page = "lan"
                    end
                end,
            },
            {
                label = tr("返回主页", "Back"),
                color = INK_MUTED,
                action = function()
                    M.back()
                end,
            },
        }
        renderActionList(
            actions,
            90,
            23,
            49,
            37,
            138,
            state.col == 1,
            assets,
            origin,
            text,
            hit,
            key,
            clicked,
            moved,
            function()
                state.col = 1
            end
        )

        renderRightList(
            listRows,
            tr("已收藏与最近", "Saved & Recent"),
            tr("尚未收藏常驻服务器", "No saved servers yet"),
            tr("可点左侧收藏常驻服或直连", "Add a server or connect directly"),
            true,
            assets,
            origin,
            text,
            hit,
            key,
            clicked,
            moved,
            function(row)
                connectEndpoint(ui, endpoint, row.address)
            end,
            function(row)
                state.modal, state.modalSel, state.removeIndex = "remove_server", 1, row.savedIndex
            end
        )
        return true
    end

    -- state.view == "more"
    assets.panel(origin, true)
    centeredText(assets, text, tr("更多与设置", "More & Settings"), 238, 53, 16, INK, 160)
    local routeText, routeColor = M.routingHint(status)
    centeredText(assets, text, routeText, 238, 78, 10, routeColor, 166)

    local mods = state.mods
    local rows = {
        {
            label = state.lang == "auto" and tr("语言：跟随游戏", "Language: Auto")
                or tr("语言：中文", "Language: English"),
            action = function()
                state.lang = ({ auto = "zh", zh = "en", en = "auto" })[state.lang]
                savePrefs()
            end,
        },
        {
            label = tr(
                "局内延迟：" .. (state.ping and "显示" or "隐藏"),
                "In-run Ping: " .. (state.ping and "On" or "Off")
            ),
            action = function()
                state.ping = not state.ping
                savePrefs()
            end,
        },
        {
            label = tr("已启用 Mod（" .. #mods .. "）", "Enabled Mods (" .. #mods .. ")"),
            action = function()
                state.modal = "mods"
                state.modalSel = 1
            end,
        },
    }
    if n.menu_official then
        rows[#rows + 1] = {
            label = tr("官方联机入口", "Official Online"),
            action = function()
                if runCommand("close") then
                    n.menu_official()
                    keep = false
                end
            end,
        }
    end
    rows[#rows + 1] = {
        label = tr("返回主页", "Back"),
        color = INK_MUTED,
        action = function()
            M.back()
        end,
    }
    renderActionList(
        rows,
        99,
        21,
        175,
        163,
        140,
        true,
        assets,
        origin,
        text,
        hit,
        key,
        clicked,
        moved
    )
    return keep
end

function M.render(ui, status, assets, origin, text, hit, key, clicked, moved, typed, endpoint)
    local keep =
        renderPage(ui, status, assets, origin, text, hit, key, clicked, moved, typed, endpoint)
    if keep and not state.modal and state.errorText ~= "" then
        centeredText(assets, text, state.errorText, 240, 220, 10, INK_ERR, 280)
    end
    return keep
end
return M
