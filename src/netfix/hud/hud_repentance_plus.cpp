// The engine HUD's parts a mode hides or moves, Repentance+ (J527). Interface: netfix/hud/hud.h.
// Entry points and sites: entrypoints.h S144, signatures.inc S145, layout.h S146; the facts behind
// them (static analysis of J522) are in outer build/tft/u5/re/notes.md sections 1-3, 8 and 9.
//   * StatHUD (HUD + layout::hudMode::statHud): StatHUD::Update asks GetPlayerId for every player
//     each frame (FoundHUD on); GetPlayerId writes a player into a free slot, Render returns at
//     once while both slots are empty. StatHUD::Reset clears both slots.
//   * HistoryHUD (HUD + layout::hud::history): RecomputeAll fills its slots (HUD::PostUpdate runs
//     it once while the "built" byte at +0x28 is 0, and on item changes). HistoryHUD::Clear
//     empties both slots and their item lists and sets the byte to 0.
//   * HUD::RenderBossBar (entry::hUDRenderBossBar, thiscall, two dwords on the stack, ret 8) is
//     HUD::Render's last call and the only reader of hudMode::bossBarOffset (the HUD layout at
//     the top of HUD::Render rewrites it each frame from the HUD offset). With the bottom byte
//     (hudMode::bossBarBottom) or the player's BossHpOnBottom set, the bar is at y = H - 40 +
//     offset, else at the top. The bottom byte is set by two bosses' AI and cleared only on the
//     bar's not-drawn paths and by the HUD's reset, so the hook puts both fields back.
#include "netfix/hud/hud.h"
#include "netfix/code_patch.h"
#include "core/netfix/features.h"
#include "core/netfix/hud.h"
#include "diagnostics/runtime_log.h"
#include "engine/versions/repentance_plus/entrypoints.h"
#include "engine/versions/repentance_plus/layout.h"
#include <MinHook.h>
#include <windows.h>
#include <cstdint>
#include <string>
#include <utility>

namespace isaac::netfix::hud {
namespace {
namespace entry = engine::repentance_plus::entry;
namespace globals = engine::repentance_plus::globals;
namespace layout = engine::repentance_plus::layout;
using Address = std::uintptr_t;
using ObjectCall = void(__attribute__((thiscall)) *)(void* object);
using RenderBossBar = void(__attribute__((thiscall)) *)(void* hud, std::uint32_t, std::uint32_t);

constexpr int luaNil = 0;

// The code bytes a mode flips (netfix/code_patch.h checks the window before every write; J527).
// HUD::Render, `mov byte [ebp-0x6e], 1` at 0x5c40a7: "achievements off" (a seeded run, a seed
// effect, mods or the debug console, an online game, a challenge) queues frame 5 of hudpickups,
// the badge under the key counter. With 0 it is never queued; the daily (frame 8), hard (4) and
// greed badges keep their own conditions.
constexpr code_patch::Site achievementsBadge{"HUD.Render achievements-off badge",
                                             0x5c40a7,
                                             {0xc6, 0x45, 0x92, 0x01, 0x8b, 0x86, 0x4c, 0x66, 0x02,
                                              0x00, 0x89, 0x85, 0x6c, 0xff, 0xff, 0xff},
                                             0xffff,
                                             3,
                                             0x00};
static_assert(code_patch::valid(achievementsBadge));
// Minimap::Update, `cmp dword [edi+8], 0x0a` at 0x5ad11b: the map key held for exactly 10 frames
// shows the floor name banner at the bottom (Level 0x754170 -> HUD_Message::Show, no auto-hide);
// the count starts at 1, so with 0 it never matches. The banner of a new floor (at the top, shown
// from elsewhere) is not affected; letting go of the key still hides the main message as before.
constexpr code_patch::Site mapKeyBanner{"Minimap.Update map-key floor banner",
                                        0x5ad11b,
                                        {0x83, 0x7f, 0x08, 0x0a, 0x75, 0x09, 0x6a, 0x01, 0x8b, 0xca,
                                         0xe8, 0x46, 0x70, 0xda, 0xff, 0x8b},
                                        0xffff,
                                        3,
                                        0x00};
static_assert(code_patch::valid(mapKeyBanner));

// One flipped byte: refused for good once its window reads wrong.
struct Patch {
    const code_patch::Site& site;
    bool patched = false;
    bool refused = false;
};

lua::API lua{};
Address image = 0;
Toggle stats, items;
float bossOffset = 0.0f; // hud_boss_dy in effect; 0 = the engine's own placement
enum class HookState { none, installed, failed } bossHook = HookState::none;
RenderBossBar originalBossBar = nullptr;
Patch badge{achievementsBadge}, banner{mapKeyBanner};
Lease lease; // U5 2b: staleFrames rendered frames without a setter call give the HUD back
bool flip(Patch& patch, bool wanted);
void giveBack();

template <class T> T& at(Address object, unsigned offset) {
    return *reinterpret_cast<T*>(object + offset);
}
Address hudObject() {
    const auto game = image ? at<Address>(image, globals::game) : 0;
    return game ? game + layout::game::hud : 0;
}
bool switchOn() {
    return switches().enabled(Feature::modeHud);
}
bool argument(lua_State* L, int index) {
    return lua.getTop(L) >= index && lua.toBoolean(L, index) != 0;
}

// Empties a column once when its flag changes (main thread, outside the HUD's own calls).
void apply(Toggle& toggle, bool wanted, unsigned offset, std::uint32_t reset) {
    const auto change = toggle.step(wanted);
    const auto hud = hudObject();
    if (!change || !hud)
        return;
    reinterpret_cast<ObjectCall>(image + reset)(reinterpret_cast<void*>(hud + offset));
    toggle.applied(*change);
}

bool hookBossBar();
// U5 2b: every setter call renews the lease; asking for anything installs the frame clock.
void renewed(bool asking) {
    lease.renew();
    if (asking)
        hookBossBar();
}

int hideParts(lua_State* L) {
    const bool on = switchOn();
    const bool hideStats = on && argument(L, 1), hideItems = on && argument(L, 2);
    renewed(hideStats || hideItems);
    statsHidden().store(hideStats, std::memory_order_relaxed);
    itemsHidden().store(hideItems, std::memory_order_relaxed);
    apply(stats, hideStats, layout::hudMode::statHud, entry::frontendStatHUDReset);
    apply(items, hideItems, layout::hud::history, entry::historyHUDClear);
    lua.pushBoolean(L, hideStats);
    lua.pushBoolean(L, hideItems);
    return 2;
}

// HUD::RenderBossBar with the mode's lift: the bar forced to the bottom and moved by bossOffset
// for this one call; both fields go back as the engine left them for the frame.
void __attribute__((fastcall)) renderBossBar(void* hud, void*, std::uint32_t first,
                                             std::uint32_t second) {
    // U5 2b: the HUD's last call each rendered frame is the settings' clock
    if (lease.tick())
        giveBack();
    const float lift = bossOffset;
    if (lift == 0.0f || !hud) {
        originalBossBar(hud, first, second);
        return;
    }
    const auto object = reinterpret_cast<Address>(hud);
    auto& bottom = at<std::uint8_t>(object, layout::hudMode::bossBarBottom);
    auto& offset = at<float>(object, layout::hudMode::bossBarOffset);
    const std::uint8_t engineBottom = bottom;
    const float engineOffset = offset;
    bottom = 1;
    offset = engineOffset + lift;
    originalBossBar(hud, first, second);
    offset = engineOffset;
    if (!engineBottom)
        bottom = 0;
}

// The hook is created on the first setting a mode asks for (it is also the settings' clock, U5 2b);
// nothing is hooked before a mode asks.
bool hookBossBar() {
    if (bossHook != HookState::none)
        return bossHook == HookState::installed;
    auto* target = reinterpret_cast<void*>(image + entry::hUDRenderBossBar);
    bool ok = MH_CreateHook(target, reinterpret_cast<void*>(renderBossBar),
                            reinterpret_cast<void**>(&originalBossBar)) == MH_OK;
    if (ok && MH_EnableHook(target) != MH_OK) {
        MH_RemoveHook(target);
        ok = false;
    }
    bossHook = ok ? HookState::installed : HookState::failed;
    logging::write(std::string("netfix hud boss bar hook ") + (ok ? "installed" : "failed"));
    return ok;
}

int bossBarLift(lua_State* L) {
    const bool given = lua.getTop(L) >= 1 && lua.type(L, 1) != luaNil;
    const float lift = given ? bossLift(lua.checkNumber(L, 1)) : 0.0f;
    renewed(false);
    if (!switchOn() || (lift != 0.0f && !hookBossBar())) {
        bossOffset = 0.0f;
        lua.pushBoolean(L, false);
        return 1;
    }
    bossOffset = lift;
    lua.pushNumber(L, lift);
    return 1;
}

// Brings a flipped byte to the wanted state; the result is whether the mode's value is in effect.
bool flip(Patch& patch, bool wanted) {
    if (patch.refused || wanted == patch.patched)
        return patch.patched && !patch.refused;
    if (!code_patch::apply(image, patch.site, wanted)) {
        patch.refused = true;
        return false;
    }
    patch.patched = wanted;
    return wanted;
}
int hideBadge(lua_State* L) {
    const bool wanted = switchOn() && argument(L, 1);
    renewed(wanted);
    lua.pushBoolean(L, flip(badge, wanted));
    return 1;
}
int hideMapBanner(lua_State* L) {
    const bool wanted = switchOn() && argument(L, 1);
    renewed(wanted);
    lua.pushBoolean(L, flip(banner, wanted));
    return 1;
}

// U5 2b: the mode stopped calling (staleFrames rendered frames): the engine's HUD as it was.
void giveBack() {
    statsHidden().store(false, std::memory_order_relaxed);
    itemsHidden().store(false, std::memory_order_relaxed);
    apply(stats, false, layout::hudMode::statHud, entry::frontendStatHUDReset);
    apply(items, false, layout::hud::history, entry::historyHUDClear);
    bossOffset = 0.0f;
    flip(badge, false);
    flip(banner, false);
    logging::write("netfix hud settings stale: the engine's HUD given back");
}
} // namespace

bool bind(lua_State* L, lua::Module module) {
    if (!lua.load(module, {lua::Symbol::pushClosure, lua::Symbol::setField,
                           lua::Symbol::pushBoolean, lua::Symbol::pushNumber, lua::Symbol::getTop,
                           lua::Symbol::toBoolean, lua::Symbol::type, lua::Symbol::checkNumber}))
        return false;
    image = reinterpret_cast<Address>(GetModuleHandleW(nullptr));
    const std::pair<const char*, lua::Function> functions[] = {{"hud_hide", hideParts},
                                                               {"hud_boss_dy", bossBarLift},
                                                               {"hud_badge", hideBadge},
                                                               {"hud_map_banner", hideMapBanner}};
    for (const auto& [key, function] : functions) {
        lua.pushClosure(L, function, 0);
        lua.setField(L, -2, key);
    }
    return true;
}
} // namespace isaac::netfix::hud
