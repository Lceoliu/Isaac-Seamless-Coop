#pragma once
#include "engine/lua_api.h"

// The game's localised text for a mode's own HUD (outer docs/tft U5, native part 2a): item,
// trinket, card and pill names and descriptions as the engine's string table holds them. Read
// only; nothing on the wire. Needs switch autochess (off: always nil).
//
// Function on the netfix native table (native.netfix):
//
//   text(category, key[, language]) -> string | nil
//       category: the table's category, case-insensitive ("Items" for collectible and trinket
//       names / descriptions, "PocketItems" for cards, runes and pill effects, "Players",
//       "Entities"); key: the entry's key with or without its leading '#' (an ItemConfig name such
//       as "#THE_SAD_ONION_NAME"); language: the table's language id (0 English, 13 Simplified
//       Chinese, ...), by default the language the game runs in. The result is a copy of the
//       table's UTF-8 text, or nil when the category, key or language is unknown or the entry is
//       untranslated (never the engine's "StringTable::..." error text). category and key must be
//       strings (a Lua error otherwise), language an integer when given.
//       The table is loaded once at start-up, so a result never changes: callers cache it per
//       (category, key, language) and ask once. Upstream's item banner hook watches the same
//       lookup in a short queue, which per-frame calls would crowd.
//
// Repentance+ only (text_repentance_plus.cpp); on other backends the function is missing.
namespace isaac::netfix::text {
// Adds the function to the table on top of the Lua stack.
bool bind(lua_State* state, lua::Module module);
} // namespace isaac::netfix::text
