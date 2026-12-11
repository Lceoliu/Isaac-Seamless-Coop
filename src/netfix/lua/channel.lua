-- netfix channel: receive by kind for Lua users of the extension channel (outer docs/DESIGN_FEEL.md
-- 2.12, netfix/README.md section 5). Embedded as module "netfix/channel" (seam S28); it runs before
-- the other netfix modules (the list is sorted by file name).
--
--   netfix.on(kind, handler)   handler(slot, bytes, reliable, kind) for every message of that kind;
--                              kind must be a registered script kind or an experimental kind; a
--                              second handler for the same kind raises an error
--   netfix.dispatch()          delivers what is waiting (also done before every receive() and,
--                              once a handler exists, after every update and every render)
--   netfix.receive()           unchanged for kinds without a handler, in arrival order
--
-- Until the first on() it changes nothing: receive() stays the native function and no callback is
-- registered.
local native = _IsaacLan
local netfix = native and native.netfix
local M = {}
if not (netfix and netfix.receive and netfix.kind) then
    return M
end

local raw = netfix.receive
local handlers, others = {}, {}
local owner = { Name = "Seamless Coop / channel" }
local hooked = false

local function deliver(handler, slot, bytes, reliable, kind)
    local ok, err = pcall(handler, slot, bytes, reliable, kind)
    if not ok then
        M.errors = (M.errors or 0) + 1
        if M.errors <= 5 then
            Isaac.DebugString(
                "LAN_NETWORK NETFIX_CHANNEL handler error kind=" .. kind .. " " .. tostring(err)
            )
        end
    end
end
-- Moves every waiting message either to its kind's handler or to the queue receive() serves.
function M.dispatch()
    if next(handlers) == nil then
        return -- nothing subscribed: receive() is still the native function and owns the inbox
    end
    for _ = 1, 256 do
        local slot, kind, bytes, reliable = raw()
        if not slot then
            return
        end
        local handler = handlers[kind]
        if handler then
            deliver(handler, slot, bytes, reliable, kind)
        else
            others[#others + 1] = { slot, kind, bytes, reliable }
        end
    end
end
local function receive()
    M.dispatch()
    local message = table.remove(others, 1)
    if message then
        return table.unpack(message, 1, 4)
    end
end
function M.on(kind, handler)
    if type(kind) ~= "number" or type(handler) ~= "function" then
        error("netfix.on(kind, handler): a kind number and a function", 2)
    end
    if not netfix.kind(kind) then
        error(
            string.format(
                "netfix.on: kind 0x%02x is neither a registered script kind nor experimental",
                kind
            ),
            2
        )
    end
    if handlers[kind] then
        error(string.format("netfix.on: kind 0x%02x already has a handler", kind), 2)
    end
    handlers[kind] = handler
    netfix.receive = receive
    if not hooked then
        hooked = true
        Isaac.AddCallback(owner, ModCallbacks.MC_POST_UPDATE, M.dispatch)
        Isaac.AddCallback(owner, ModCallbacks.MC_POST_RENDER, M.dispatch)
    end
end
netfix.on, netfix.dispatch = M.on, M.dispatch
return M
