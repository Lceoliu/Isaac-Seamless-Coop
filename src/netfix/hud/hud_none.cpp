// The HUD settings on a backend without them (Repentance): the native table gets no hud_*
// functions, so Lua sees them missing (netfix/hud/hud.h).
#include "netfix/hud/hud.h"

namespace isaac::netfix::hud {
bool bind(lua_State*, lua::Module) {
    return true;
}
} // namespace isaac::netfix::hud
