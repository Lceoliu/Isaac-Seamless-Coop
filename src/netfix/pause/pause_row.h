#pragma once
#include "engine/lua_api.h"
#include <cstdint>

// The mode's own row in the native pause menu (outer docs/tft/tasks/UI3, section 3). Local display
// and input only; nothing on the wire. Portable decisions: core/netfix/pause_row.h.
//
// Function on the netfix native table (native.netfix):
//
//   pause_row(on[, close[, stuff]]) -> {active, extra, panel, stuff, actions, selection, anim,
//                                       frame}
//       A mode calls it every frame it wants the row (the run is on screen); on = false gives the
//       menu back. While on, the pause menu is on its root page and drawn with its small sprite
//       (gfx/ui/PauseScreen_small.anm2), `active` is true: the native paper and cursor layers are
//       hidden and the caller draws the whole menu (the four printed rows and its own one) and the
//       cursor; Down from MY STUFF / Up from EXIT GAME select the row (`extra`), Confirm on it
//       opens the mode's page (`panel`); while the page is open every menu input is swallowed and
//       its triggered actions come back as a bit mask (`actions`, bit = action id, cleared by each
//       call). close = true closes the page. U4: stuff = true makes Confirm on MY STUFF open
//       the mode's own Stuff page instead of the engine's (`panel` and `stuff` true; the row's
//       page: `panel` true, `stuff` false). selection: the native one (0..3); anim / frame: the
//       paper's current animation ("Appear", "Idle", "Dissapear") and frame, so the caller can
//       follow the native slide in and out. Anything else (another page, the large sprite, no
//       game): {active = false} and the native menu is untouched. When the calls stop for 250 ms
//       the layers come back on their own.
//
// Repentance+ only (pause_row_repentance_plus.cpp); on other backends the function is missing.
namespace isaac::netfix::pause_row {
// Adds the function to the table on top of the Lua stack and installs the input hook
// (core/netfix/pause_row.h inputHook, read by seam S140).
bool bind(lua_State* state, lua::Module module);
} // namespace isaac::netfix::pause_row
