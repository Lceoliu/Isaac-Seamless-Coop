// The game's localised text on a backend without it (Repentance): the native table gets no text
// function, so Lua sees it missing (netfix/text/text.h).
#include "netfix/text/text.h"

namespace isaac::netfix::text {
bool bind(lua_State*, lua::Module) {
    return true;
}
} // namespace isaac::netfix::text
