// The game's localised text, Repentance+ (J514). Interface: netfix/text/text.h.
// Facts (static analysis of J514, outer build/tft/u5/re/notes.md section 10), all through the
// version archive's existing constants, no seam:
//   * StringTable::GetString (entry::stringTableLookup; thiscall, ret 0x10): this = Manager +
//     layout::manager::stringTable, arguments (category, language, key without '#', bool*
//     missing). Category and key are matched case-insensitively. On success *missing = 0 and the
//     result points into the table; every failure sets *missing = 1 and returns a static
//     "StringTable::..." text. A null category or key crashes it, so both are checked strings.
//   * The table's first field is the language the game runs in; the table is loaded once while
//     the Manager starts and freed only at shutdown, so its pointers stay valid (copied anyway).
//   * The same call as the archive's character catalogue (displayName, "Players"). Upstream's
//     item_presentation hooks this function and records successful lookups during a network game.
#include "netfix/text/text.h"
#include "core/netfix/features.h"
#include "engine/versions/repentance_plus/entrypoints.h"
#include "engine/versions/repentance_plus/layout.h"
#include <windows.h>
#include <cstdint>
#include <limits>

namespace isaac::netfix::text {
namespace {
namespace entry = engine::repentance_plus::entry;
namespace globals = engine::repentance_plus::globals;
namespace layout = engine::repentance_plus::layout;
using Address = std::uintptr_t;
using Lookup = const char*(__attribute__((thiscall)) *)(void* table, const char* category,
                                                        int language, const char* key,
                                                        bool* missing);

constexpr int luaNil = 0;

lua::API lua{};
Address image = 0;

template <class T> T& at(Address object, unsigned offset) {
    return *reinterpret_cast<T*>(object + offset);
}
int nothing(lua_State* L) {
    lua.setTop(L, lua.getTop(L) + 1); // one nil
    return 1;
}

int localText(lua_State* L) {
    const char* category = lua.checkString(L, 1, nullptr);
    const char* key = lua.checkString(L, 2, nullptr);
    const bool given = lua.getTop(L) >= 3 && lua.type(L, 3) != luaNil;
    const long long language = given ? lua.checkInteger(L, 3) : 0;
    if (!switches().enabled(Feature::modeHud) || !image)
        return nothing(L);
    if (*key == '#')
        ++key;
    if (!*category || !*key || language < std::numeric_limits<int>::min() ||
        language > std::numeric_limits<int>::max())
        return nothing(L);
    const auto manager = at<Address>(image, globals::manager);
    if (!manager)
        return nothing(L);
    const auto table = manager + layout::manager::stringTable;
    bool missing = true;
    const char* result = reinterpret_cast<Lookup>(image + entry::stringTableLookup)(
        reinterpret_cast<void*>(table), category,
        given ? static_cast<int>(language) : at<int>(table, 0), key, &missing);
    if (missing || !result)
        return nothing(L);
    lua.pushString(L, result);
    return 1;
}
} // namespace

bool bind(lua_State* L, lua::Module module) {
    if (!lua.load(module, {lua::Symbol::pushClosure, lua::Symbol::setField, lua::Symbol::pushString,
                           lua::Symbol::checkString, lua::Symbol::checkInteger, lua::Symbol::getTop,
                           lua::Symbol::setTop, lua::Symbol::type}))
        return false;
    image = reinterpret_cast<Address>(GetModuleHandleW(nullptr));
    lua.pushClosure(L, localText, 0);
    lua.setField(L, -2, "text");
    return true;
}
} // namespace isaac::netfix::text
