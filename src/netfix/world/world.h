#pragma once
#include "engine/lua_api.h"

// netfix switch `world`: native room placement for an instanced world (outer docs/tft/DIRECTION.md
// section 2; results docs/tft/W1_RESULTS.md). Portable rules: core/netfix/world.h.
//
// Functions on the netfix native table (native.netfix, i.e. _IsaacLan.netfix):
//
//   world_blueprint(rooms, start) -> true | false, reason
//       Keeps a blueprint for every floor this end generates from now on (local switch `world`
//       on; a guest that keeps none follows the host through world_retain). rooms: an array of
//       {index, shape, stage, type, variant[, seed]} (anchor cell row * 13 + column, RoomShape,
//       template key, seed 0 or missing = derived); start: 1-based position of the starting room.
//       The next Level::generate_dungeon does not run the random generator: it looks every
//       template up (RoomConfig::GetRoomByStageTypeAndVariant), places the rooms in list order
//       with the engine's Level::place_room, sets the starting room and returns to Level::Init,
//       which links doors (none: no two rooms touch), loads the starting room, updates the map
//       and runs MC_POST_NEW_LEVEL as for any floor. A blueprint floor carries no curses. Any
//       template that is missing or of another shape: the floor is generated as usual and the
//       log says why. Only the ordinary generator is replaced (not Greed, Home, the Blue Womb,
//       the Ascent or Red Redemption floors). world_blueprint() with no argument drops it.
//   world_rooms() -> rooms, info
//       The floor's room list as this end has it: one {list, grid, safe, dimension, shape, stage,
//       type, variant, visited, doors, saved, effects, cells = {...}} per descriptor 0..count-1
//       (saved / effects: records in the descriptor's saved entities and saved floor effects);
//       info = {count, start, built (floors built from a blueprint), cells (occupied cells of
//       dimension 0)}.
//   world_templates(stage, type, shape) -> {{variant, subtype, difficulty, weight, doors, spawns,
//       npcs, grids, width, height}, ...}   the stage's templates (type / shape 0 = any)
//   room_reset(index[, stage, type, variant[, seed]]) -> true | false, reason
//       Host (authority) only, switch on: the room at that cell of dimension 0 goes back to its
//       template's first-visit state (RoomDescriptor destructor + constructor, as REPENTOGON's
//       RoomDescriptor::Reset, then its place on the floor is restored). With a template key the
//       room takes that template (same shape only); seed > 0 re-seeds it. Refused while anyone
//       holds the room (rooms::roomInUse) or it is the native current room.
//   world_retain(map, indexField, dimensionField) -> true, changed
//       Replica only: after the authority's room layouts were registered (bridge/sync/replica.lua,
//       seam S134), drops every map cell of rooms the authority does not list (a replica generates
//       its floor itself, so a blueprint floor would otherwise keep the replica's own rooms) and
//       refreshes the map caches when something changed.
//   world_minimap(hidden) -> hidden
//       Local display only (switch on): while hidden, this end does not draw the engine's minimap,
//       neither the small one nor the map button's large one (core/netfix/world.h minimapHidden,
//       seam S136). A mode sets it while its run is on screen.
//   world_hud_personal(on) -> on
//       Local display only (switch on): while on, the engine's HUD shows this end's own players
//       only - no team panels, and the local player in the single-player layout - as it does with
//       more than four seats (core/netfix/world.h hudPersonal, seam S138). A mode sets it while
//       its run is on screen.
//
// A blueprint is set on each end by Lua: the host's mode sets it (src/netfix/lua/world.lua
// provide), and that module sends it to every guest that lists `world` (kind 0x83
// world_blueprint) before a run starts, so a guest builds the same floor itself; world_retain
// stays the fallback for a floor a guest generated without it.
namespace isaac::netfix::world {
// Adds the functions to the table on top of the Lua stack.
bool bind(lua_State* state, lua::Module module);
} // namespace isaac::netfix::world
