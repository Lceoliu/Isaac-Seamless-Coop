#pragma once
#include "engine/lua_api.h"

// The engine HUD's parts a mode hides or moves on this end (outer docs/tft U5, native part 2a).
// Local display only; nothing on the wire; the player's Options are never written. Portable
// decisions: core/netfix/hud.h. A mode calls each setter every frame its run is on screen and
// gives the engine its HUD back with false / nil when the run is over; with no call nothing
// changes. Every setter needs switch autochess (off: the call changes nothing and returns false).
//
// Functions on the netfix native table (native.netfix):
//
//   hud_hide(stats, items) -> stats, items
//       stats: the stat column under the pickups (StatHUD) registers no player on this end, so it
//       draws nothing; items: the same for the item history column on the right (HistoryHUD).
//       Seams S142 / S143 return "no slot" from the columns' player lookups; on each change the
//       column is emptied once (StatHUD::Reset, HistoryHUD::Clear), and on the way back the engine
//       registers the players again by itself (StatHUD::Update looks every player up each frame;
//       HistoryHUD::Clear drops the "built" flag, so HUD::PostUpdate rebuilds the column). The
//       results are the flags in effect.
//
//   hud_boss_dy(dy | nil) -> lift | false
//       The boss health bar, forced to the bottom of the screen, moved by dy pixels (negative is
//       up; clamped to [-80, 0], core/netfix/hud.h bossLift). nil or 0: the engine places the bar
//       (top or bottom as the player's BossHpOnBottom and the boss say). Done inside
//       HUD::RenderBossBar for that call only, the player's option untouched. The result is the
//       lift in effect (a number, 0 = the engine's own placement), or false when the switch is
//       off or the hook could not be installed (then nothing is moved).
//
//   hud_badge(hidden) -> hidden
//       The "achievements off" badge under the key counter (on for any modded game) is not drawn:
//       one byte of HUD::Render's code flipped (netfix/code_patch.h, checked against the J514
//       bytes around it before every write; refused for good if they differ), put back with
//       false. The daily, hard and greed badges are not affected. The result is whether the badge
//       is hidden now (false with the switch off or a refused site).
//
//   hud_map_banner(hidden) -> hidden
//       Holding the map key no longer shows the floor name banner at the bottom of the screen
//       (one byte of Minimap::Update's code, checked the same way). The banner of a new floor at
//       the top is not affected. The result is whether the banner is suppressed now.
//
// Repentance+ only (hud_repentance_plus.cpp); on other backends the functions are missing.
namespace isaac::netfix::hud {
// Adds the functions to the table on top of the Lua stack.
bool bind(lua_State* state, lua::Module module);
} // namespace isaac::netfix::hud
