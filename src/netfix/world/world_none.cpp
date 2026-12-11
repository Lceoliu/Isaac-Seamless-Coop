// netfix switch `world` on a backend without native room placement (Repentance): the native table
// gets no world functions, so Lua sees them missing (netfix/world/world.h).
#include "netfix/world/world.h"

namespace isaac::netfix::world {
bool bind(lua_State*, lua::Module) {
    return true;
}
} // namespace isaac::netfix::world
