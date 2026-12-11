// The pause menu's extra row on a backend without it (Repentance): the native table gets no
// pause_row, so Lua sees it missing, and no input hook is installed (netfix/pause/pause_row.h).
#include "netfix/pause/pause_row.h"

namespace isaac::netfix::pause_row {
bool bind(lua_State*, lua::Module) {
    return true;
}
} // namespace isaac::netfix::pause_row
