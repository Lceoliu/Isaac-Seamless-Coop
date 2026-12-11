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
}

local INK = KColor(0.21, 0.16, 0.14, 1)
local INK_MUTED = KColor(0.46, 0.39, 0.35, 1)
local INK_GOOD = KColor(0.20, 0.44, 0.22, 1)
local INK_WARN = KColor(0.56, 0.34, 0.16, 1)
local INK_ERR = KColor(0.58, 0.17, 0.15, 1)
local INK_DIM = KColor(0.58, 0.52, 0.48, 0.72)

local LIST_VISIBLE = 5

local state = {
    loaded = false,
    view = "home", -- "home" | "friends" | "servers" | "more"
    col = 1, -- 1 = primary/left column, 2 = right list column
    sel = 1,
    listSel = 1,
    scroll = 0,
    modal = nil, -- nil | "direct" | "add_server" | "mods"
    modalSel = 1,
    editing = nil, -- nil | "direct" | "add_addr" | "add_name"
    address = "",
    serverName = "",
    errorText = "",
    lang = "zh",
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

local function defaultLanguage()
    if _G.Options and _G.Options.Language == "en" then
        return "en"
    end
    return "zh"
end

local function tr(zh, en)
    return state.lang == "en" and en or zh
end

local function ensureLoaded()
    if state.loaded then
        return
    end
    state.loaded = true
    state.lang = defaultLanguage()
    local cfg = netfixCfg()
    if not cfg.online_file then
        return
    end
    if cfg.last_server then state.lastAddr, state.lastName = cfg.last_server() end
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
        lines[#lines + 1] = table.concat({ srv.name ~= "" and srv.name or srv.address, srv.address, srv.mode or "" }, "\t")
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
        n.menu_text_begin(value or "", field == "add_name" and "label" or "ip")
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
    state.scroll = 0
    state.modal = nil
    state.modalSel = 1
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
    state.scroll = 0
    state.errorText = ""
    if viewName == "more" then
        state.mods, state.modsEnabled = netfixCfg().online_mods()
    end
    if viewName == "friends" and status and status.steamAvailable and not status.steamBusy then
        runCommand("steam_browse")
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
        local keyRow = active and state.sel == i and (key == Key.enter or key == Key.space)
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

local function renderModal(ui, assets, origin, text, hit, key, clicked, moved, typed, endpoint)
    drawPaperModal(origin)
    if state.editing == "direct" and typed ~= nil then
        if state.address ~= typed then state.errorText = "" end
        state.address = typed
    elseif state.editing == "add_addr" and typed ~= nil then
        if state.address ~= typed then state.errorText = "" end
        state.address = typed
    elseif state.editing == "add_name" and typed ~= nil then
        state.serverName = typed
    end

    if state.editing and key == Key.enter then
        if state.editing == "direct" then
            connectEndpoint(ui, endpoint, state.address)
        else
            state.modalSel = state.editing == "add_addr" and 2 or 3
            endText()
        end
        key = 0
        if not state.modal then return true end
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
                y = 152,
                label = tr("连接", "Connect"),
                action = function()
                    connectEndpoint(ui, endpoint, state.address)
                end,
            },
            {
                y = 170,
                label = tr("取消", "Cancel"),
                action = function()
                    M.back()
                end,
            },
        }
        if state.errorText ~= "" then
            centeredText(assets, text, state.errorText, 240, 134, 10, INK_ERR, 180)
        else
            centeredText(
                assets,
                text,
                state.editing
                        and tr("直接输入地址后按回车", "Type address then press Enter")
                    or tr("选中首行可输入或粘贴地址", "Select line above to edit"),
                240,
                134,
                10,
                INK_MUTED,
                180
            )
        end
        state.modalSel = clampSelection(#items, state.modalSel)
        if key == Key.up then
            state.modalSel = clampSelection(#items, state.modalSel - 1)
        elseif key == Key.down then
            state.modalSel = clampSelection(#items, state.modalSel + 1)
        end
        for i, item in ipairs(items) do
            if moved and hit(148, item.y - 2, 184, 16) then
                state.modalSel = i
            end
            if state.modalSel == i then
                assets.pointer(origin, 152, item.y + 4)
            end
            text(item.label, 164, item.y, 12, item.color or INK, 164)
            if
                (clicked and hit(148, item.y - 2, 184, 16))
                or (state.modalSel == i and (key == Key.enter or key == Key.space))
            then
                item.action()
                break
            end
        end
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
                y = 104,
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
                y = 123,
                label = tr("备注：", "Name: ")
                    .. (state.serverName ~= "" and state.serverName or tr("可选", "Optional")),
                color = state.serverName ~= "" and INK or INK_MUTED,
                action = function()
                    beginText("add_name", state.serverName)
                end,
            },
            {
                y = 154,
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
                y = 172,
                label = tr("取消", "Cancel"),
                action = function()
                    M.back()
                end,
            },
        }
        if state.errorText ~= "" then
            centeredText(assets, text, state.errorText, 240, 140, 10, INK_ERR, 180)
        end
        state.modalSel = clampSelection(#items, state.modalSel)
        if key == Key.up then
            state.modalSel = clampSelection(#items, state.modalSel - 1)
        elseif key == Key.down then
            state.modalSel = clampSelection(#items, state.modalSel + 1)
        end
        for i, item in ipairs(items) do
            if moved and hit(148, item.y - 2, 184, 16) then
                state.modalSel = i
            end
            if state.modalSel == i then
                assets.pointer(origin, 152, item.y + 4)
            end
            text(item.label, 164, item.y, 12, item.color or INK, 164)
            if
                (clicked and hit(148, item.y - 2, 184, 16))
                or (state.modalSel == i and (key == Key.enter or key == Key.space))
            then
                item.action()
                break
            end
        end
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
    centeredText(assets, text, header, 350, 58, 16, INK, 190)
    local countText = (#rows == 0) and tr("暂无条目", "None yet")
        or tr("共 " .. #rows .. " 项", #rows .. " total")
    centeredText(assets, text, countText, 350, 74, 10, INK_MUTED, 190)

    if #rows == 0 then
        centeredText(assets, text, emptyTitle, 350, 118, 12, INK_MUTED, 192)
        centeredText(assets, text, emptyHint, 350, 136, 10, INK_MUTED, 192)
        return
    end

    state.listSel = clampSelection(#rows, state.listSel)
    local active = (state.col == 2)
    if active then
        if key == Key.up then
            state.listSel = clampSelection(#rows, state.listSel - 1)
        elseif key == Key.down then
            state.listSel = clampSelection(#rows, state.listSel + 1)
        end
    end
    state.scroll = adjustScroll(state.listSel, state.scroll, #rows)

    local startIdx = state.scroll + 1
    local endIdx = math.min(#rows, state.scroll + LIST_VISIBLE)
    local y0, gap = 92, 26
    for i = startIdx, endIdx do
        local row = rows[i]
        local slot = i - startIdx
        local y = y0 + slot * gap
        if moved and hit(250, y - 2, 198, gap - 2) then
            state.col = 2
            state.listSel = i
        end
        if active and state.listSel == i then
            assets.pointer(origin, 248, y + 5)
        end
        local lineColor = (row.enabled == false) and INK_DIM or INK
        text(row.title, 260, y, 12, lineColor, 186)
        text(row.subtitle, 260, y + 12, 10, row.subColor or INK_MUTED, 186)
        local rowClicked = clicked and hit(250, y - 2, 198, gap - 2)
        local rowEnter = active and state.listSel == i and (key == Key.enter or key == Key.space)
        if row.enabled ~= false and (rowClicked or rowEnter) then
            onActivate(row)
            return
        end
        if allowDelete and active and state.listSel == i and onDelete
            and (key == Key.del or (Input and Input.IsButtonTriggered(Keyboard.KEY_Q, 0))) then
            onDelete(row)
            return
        end
    end

    if #rows > LIST_VISIBLE then
        centeredText(
            assets,
            text,
            tr(
                "显示 " .. startIdx .. "-" .. endIdx .. " / " .. #rows,
                startIdx .. "-" .. endIdx .. " of " .. #rows
            ),
            350,
            224,
            10,
            INK_MUTED,
            180
        )
    end
end

local function renderPage(ui, status, assets, origin, text, hit, key, clicked, moved, typed, endpoint)
    ensureLoaded()
    status = status or {}
    local cfg = netfixCfg()
    local n = native()

    if state.modal then
        assets.panel(origin, state.view == "home" or state.view == "more")
        return renderModal(ui, assets, origin, text, hit, key, clicked, moved, typed, endpoint)
    end

    local keep = true
    if state.view == "home" then
        assets.panel(origin, true)
        centeredText(assets, text, tr("线上联机", "Online Play"), 238, 56, 16, INK, 160)
        local routeText, routeColor = M.routingHint(status)
        centeredText(assets, text, routeText, 238, 74, 10, routeColor, 166)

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
        rows[#rows + 1] = {
            label = tr("返回主菜单", "Back"),
            color = INK_MUTED,
            action = function()
                keep = not runCommand("close")
            end,
        }

        local gap = #rows >= 5 and 21 or 23
        local startY = #rows >= 5 and 94 or 98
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

    if state.view == "friends" then
        assets.panel(origin, false)
        centeredText(
            assets,
            text,
            tr("和好友一起玩", "Play with Friends"),
            110,
            58,
            16,
            INK,
            146
        )
        local routeText, routeColor = M.routingHint(status)
        centeredText(assets, text, routeText, 110, 74, 10, routeColor, 150)

        local rawRooms = n.net_steam_list and n.net_steam_list() or {}
        local sorted = M.sortRooms(rawRooms)
        local roomRows = {}
        for _, room in ipairs(sorted) do
            local joinable = (not room.limit or (room.players or 1) < room.limit)
            local prefix = room.friendHost and tr("[好友] ", "[Friend] ") or ""
            local pingText = type(room.pingMs) == "number" and (room.pingMs .. " ms")
                or tr("测速中", "pinging")
            local sub = (room.players or 1) .. "/" .. (room.limit or 8) .. " ・ " .. pingText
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
                label = tr("创建好友房间", "Create Room"),
                enabled = status.steamAvailable == true and not status.steamBusy,
                action = function()
                    if runCommand("steam_create") then ui.page = "steam" end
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
            96,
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
            tr("左右键切换列表", "Left/Right switch column"),
            110,
            188,
            10,
            INK_MUTED,
            146
        )

        renderRightList(
            roomRows,
            tr("可加入房间", "Joinable Rooms"),
            status.steamAvailable
                    and tr("暂无可加入的好友房间", "No joinable rooms found")
                or tr("Steam 未就绪", "Steam unavailable"),
            status.steamAvailable
                    and tr("可点左侧创建房间或刷新", "Create a room or refresh")
                or tr("请在桌面启动 Steam 后重试", "Launch Steam and retry"),
            false,
            assets,
            origin,
            text,
            hit,
            key,
            clicked,
            moved,
            function(row)
                if runCommand("steam_join", row.id) then ui.page = "steam" end
            end
        )
        return true
    end

    if state.view == "servers" then
        assets.panel(origin, false)
        centeredText(assets, text, tr("常驻服务器", "Servers & IP"), 110, 58, 16, INK, 146)
        centeredText(
            assets,
            text,
            tr("云端常驻服与公网直连", "Dedicated hosts & direct IP"),
            110,
            74,
            10,
            INK_MUTED,
            150
        )

        local entries = serverRows()
        local listRows = {}
        for _, entry in ipairs(entries) do
            local tag = entry.recent and tr("[最近] ", "[Recent] ") or ""
            listRows[#listRows + 1] = {
                address = entry.address,
                savedIndex = entry.savedIndex,
                title = tag .. entry.name,
                subtitle = entry.savedIndex
                        and (entry.address .. tr(" ・ Q 删除", " ・ Q delete"))
                    or entry.address,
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
                    if runCommand("host", ui.port) then ui.page = "lan" end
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
            96,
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
                if row.savedIndex then
                    table.remove(state.servers, row.savedIndex)
                    saveServers()
                    state.listSel = math.max(1, math.min(state.listSel, #state.servers))
                end
            end
        )
        return true
    end

    -- state.view == "more"
    assets.panel(origin, true)
    centeredText(assets, text, tr("更多与设置", "More & Settings"), 238, 56, 16, INK, 160)
    local routeText, routeColor = M.routingHint(status)
    centeredText(assets, text, routeText, 238, 74, 10, routeColor, 166)

    local mods = state.mods
    local rows = {
        {
            label = tr("语言：中文", "Language: English"),
            action = function()
                state.lang = state.lang == "en" and "zh" or "en"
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
        94,
        22,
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
    local keep = renderPage(ui, status, assets, origin, text, hit, key, clicked, moved, typed, endpoint)
    if keep and not state.modal and state.errorText ~= "" then
        centeredText(assets, text, state.errorText, 240, 220, 10, INK_ERR, 280)
    end
    return keep
end
return M
