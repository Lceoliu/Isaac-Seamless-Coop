-- netfix product identity (milestone M1): in the product build, one line in Isaac LAN's own menu
-- names our build and its version, e.g. "Seamless Coop v1.0.0". The names come from
-- netfix/PRODUCT through native.netfix (product_name, product_name_zh). Embedded as module
-- "netfix/product" (seam S28). Seam S39 at the end of presentation/menu.lua's
-- _IsaacLanMenuRender calls the global _NetfixMenuText(text, message) with the menu's own text
-- helper (its fonts, its origin) and its translator, so the line is drawn like the menu's text and
-- uses the Chinese name exactly when the menu shows Chinese.
-- Test builds (native.netfix.product false) define nothing and the seam does nothing.
local native = _IsaacLan
local netfix = native and native.netfix
local P = {}
if not (netfix and netfix.product) then
    return P
end

local SIZE = 10 -- the menu's small font
local X, Y = 6, 4 -- top left of the menu's 480 x 270 canvas

-- The line for a language (pure; tests/netfix/victim_hits_test.lua). chinese: the menu shows its
-- Chinese source text.
function P.line(chinese, nameZh, name, version)
    return (chinese and nameZh or name) .. " " .. tostring(version)
end
-- The same language decision as upstream's menu text: message is presentation/menu.lua's
-- translator (menu_locale, from Options.Language and the native lobby); it returns its Chinese
-- source strings unchanged when the menu is in Chinese.
function P.chinese(message)
    local ok, value = pcall(message, "返回")
    return not ok or value == "返回"
end

local ink
local failures = 0
-- Seam S39. text(value, x, y, size, color) and message(value): presentation/menu.lua's helpers.
function P.draw(text, message)
    local ok, err = pcall(function()
        ink = ink or KColor(0.18, 0.14, 0.14, 0.75) -- upstream's menu ink, a little lighter
        local chinese = type(message) ~= "function" or P.chinese(message)
        text(
            P.line(chinese, netfix.product_name_zh, netfix.product_name, netfix.display_version),
            X,
            Y,
            SIZE,
            ink
        )
        local extra = rawget(_G, "_NetfixMenuExtra")
        if type(extra) == "function" then
            extra(text, chinese)
        end
    end)
    if not ok then
        failures = failures + 1
        if failures <= 3 then
            Isaac.DebugString("LAN_NETWORK NETFIX_PRODUCT ERROR " .. tostring(err))
        end
    end
end
_G._NetfixMenuText = P.draw
Isaac.DebugString(
    "LAN_NETWORK NETFIX_PRODUCT name="
        .. tostring(netfix.product_name)
        .. " version="
        .. tostring(netfix.version)
)
return P
