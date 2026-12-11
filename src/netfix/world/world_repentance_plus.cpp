// netfix switch `world`, Repentance+ (J514) backend. Interface and contract: netfix/world/world.h.
// The engine functions and layouts come from the version archive (entrypoints.h S129,
// signatures.inc S130, layout.h S131); the facts behind them are listed in outer
// docs/tft/W1_RESULTS.md. Nothing here runs before Lua sets a blueprint: the generator hook is
// created on the first world_blueprint call.
#include "netfix/world/world.h"
#include "core/netfix/features.h"
#include "core/netfix/world.h"
#include "diagnostics/runtime_log.h"
#include "engine/rooms.h"
#include "engine/versions/repentance_plus/entrypoints.h"
#include "engine/versions/repentance_plus/layout.h"
#include "runtime/session.h"
#include <MinHook.h>
#include <windows.h>
#include <algorithm>
#include <array>
#include <cstdint>
#include <optional>
#include <string>
#include <vector>

namespace isaac::netfix::world {
namespace {
namespace entry = engine::repentance_plus::entry;
namespace globals = engine::repentance_plus::globals;
namespace layout = engine::repentance_plus::layout;
namespace g = layout::game;
namespace d = layout::roomDescriptor;
namespace c = layout::roomConfig;
namespace w = layout::world;
using Address = std::uintptr_t;

constexpr int luaNil = 0, luaNumber = 3, luaTable = 5;

lua::API lua{};
Address image = 0;

template <class T> T& at(Address object, unsigned offset) {
    return *reinterpret_cast<T*>(object + offset);
}
template <class T> T engine(std::uint32_t rva) {
    return reinterpret_cast<T>(image + rva);
}
Address game() {
    return image ? at<Address>(image, globals::game) : 0;
}

using Generate = void(__attribute__((thiscall)) *)(void* level, void* rng);
using PlaceRoom = bool(__attribute__((thiscall)) *)(void* level, void* slot, void* data,
                                                    std::uint32_t seed, std::uint32_t unused,
                                                    void** placed);
using GeneratorRoom = void*(__attribute__((thiscall)) *)(void* slot, int shape, int column,
                                                         int line);
using LevelCall = void(__attribute__((thiscall)) *)(void* level);
using GetRoom = void*(__attribute__((thiscall)) *)(void* config, int stage, int type, int variant,
                                                   int mode);
using LoadStage = void(__attribute__((thiscall)) *)(void* config, int stage, int mode);
using DescriptorCall = void*(__attribute__((thiscall)) *)(void* descriptor);
using InitSeeds = void(__attribute__((thiscall)) *)(void* descriptor, void* rng);
using RoomByIndex = void*(__attribute__((thiscall)) *)(void* game, int index, int dimension);
using CacheCall = void(__attribute__((thiscall)) *)(void* cache);
using SizedDelete = void(__cdecl*)(void* pointer, std::size_t size);

struct Blueprint {
    std::vector<Room> rooms;
    int start = 1;
};
std::optional<Blueprint> blueprint;
Generate originalGenerate = nullptr;
bool hooked = false;
unsigned built = 0;

void log(const std::string& text) {
    logging::write("netfix world " + text);
}

Address roomConfig(Address level) {
    return level + w::roomConfig;
}
Address findTemplate(Address level, const Room& room) {
    return reinterpret_cast<Address>(engine<GetRoom>(entry::roomConfigGetRoom)(
        reinterpret_cast<void*>(roomConfig(level)), room.stage, room.type, room.variant, -1));
}
Address descriptorAt(int index, int dimension) {
    return reinterpret_cast<Address>(engine<RoomByIndex>(entry::engineRoomsDesc)(
        reinterpret_cast<void*>(game()), index, dimension));
}
int* mapOffsets(Address level) {
    return reinterpret_cast<int*>(level + g::mapOffsets);
}

// Level::generate_dungeon's replacement for a blueprint floor. Mirrors what the engine's own
// generator does around its placement loop: map table cleared, room count 0, one place_room per
// room, the starting room, then InitializeLilPortalRoom; Level::Init does the rest.
bool build(Address level, Address rng) {
    const auto& plan = *blueprint;
    std::vector<Address> data;
    for (std::size_t i = 0; i < plan.rooms.size(); ++i) {
        const auto& room = plan.rooms[i];
        const auto found = findTemplate(level, room);
        if (!found || at<int>(found, c::shape) != room.shape) {
            log("template_failed room=" + std::to_string(i + 1) +
                " stage=" + std::to_string(room.stage) + " type=" + std::to_string(room.type) +
                " variant=" + std::to_string(room.variant) +
                (found ? " shape=" + std::to_string(at<int>(found, c::shape)) : " missing") +
                " (random generator used)");
            return false;
        }
        data.push_back(found);
    }
    auto* offsets = mapOffsets(level);
    std::fill(offsets, offsets + listSize, -1);
    at<int>(level, g::roomCount) = 0;
    const auto floorSeed = rng ? at<std::uint32_t>(rng, 0) : 0x1234567u;
    for (std::size_t i = 0; i < plan.rooms.size(); ++i) {
        const auto& room = plan.rooms[i];
        alignas(8) std::array<std::uint8_t, w::generatorRoomSize> slot{};
        const auto slotAddress = reinterpret_cast<Address>(slot.data());
        engine<GeneratorRoom>(entry::levelGeneratorRoomConstruct)(
            slot.data(), room.shape, room.index % gridSide, room.index / gridSide);
        void* placed = nullptr;
        const auto seed = room.seed ? room.seed : roomSeed(floorSeed, static_cast<int>(i));
        const bool ok = engine<PlaceRoom>(entry::levelPlaceRoom)(
            reinterpret_cast<void*>(level), slot.data(), reinterpret_cast<void*>(data[i]), seed, 0,
            &placed);
        // The generator room's neighbour set owns one empty tree head (LevelGenerator_Room's
        // constructor); nothing else in the slot is owned.
        engine<SizedDelete>(entry::engineRoomsDelete)(
            at<void*>(slotAddress, w::generatorRoomNeighbors), w::neighborHeadSize);
        const auto descriptor = reinterpret_cast<Address>(placed);
        if (!ok || !descriptor || at<int>(descriptor, d::gridIndex) != room.index) {
            log("place_failed room=" + std::to_string(i + 1) + " (random generator used)");
            std::fill(offsets, offsets + listSize, -1);
            at<int>(level, g::roomCount) = 0;
            return false;
        }
        // No door slot is requested; the door pass finds no neighbour either (validate()).
        at<unsigned>(descriptor, d::allowedDoors) = 0;
    }
    const auto& first = plan.rooms[static_cast<std::size_t>(plan.start - 1)];
    at<int>(level, g::startingRoom) = safeIndex(first.index, first.shape);
    engine<LevelCall>(entry::levelInitializeLilPortalRoom)(reinterpret_cast<void*>(level));
    at<unsigned>(level, g::curses) = 0;
    ++built;
    log("built floor=" + std::to_string(built) +
        " stage=" + std::to_string(at<int>(level, g::stage)) +
        " rooms=" + std::to_string(at<int>(level, g::roomCount)) +
        " start=" + std::to_string(at<int>(level, g::startingRoom)));
    return true;
}

void __attribute__((fastcall)) generate(void* level, void*, void* rng) {
    if (blueprint && build(reinterpret_cast<Address>(level), reinterpret_cast<Address>(rng)))
        return;
    originalGenerate(level, rng);
}

bool hook() {
    if (hooked)
        return true;
    auto* target = reinterpret_cast<void*>(image + entry::levelGenerateDungeon);
    hooked = MH_CreateHook(target, reinterpret_cast<void*>(generate),
                           reinterpret_cast<void**>(&originalGenerate)) == MH_OK &&
             MH_EnableHook(target) == MH_OK;
    log(std::string("generator hook ") + (hooked ? "installed" : "failed"));
    return hooked;
}

int fail(lua_State* L, const std::string& reason) {
    lua.pushBoolean(L, false);
    lua.pushString(L, reason.c_str());
    return 2;
}
bool switchOn() {
    return switches().enabled(Feature::world);
}
long long integerAt(lua_State* L, int table, long long key, bool& ok) {
    const int kind = lua.rawGetI(L, table, key);
    int isNumber = 0;
    const auto value = kind == luaNumber ? lua.toInteger(L, -1, &isNumber) : 0;
    lua.setTop(L, -2);
    ok = ok && kind == luaNumber && isNumber;
    return value;
}

int setBlueprint(lua_State* L) {
    if (lua.getTop(L) == 0 || lua.type(L, 1) == luaNil) {
        const bool had = blueprint.has_value();
        blueprint.reset();
        if (had)
            log("blueprint cleared");
        lua.pushBoolean(L, true);
        return 1;
    }
    if (!switchOn())
        return fail(L, "switch world is off");
    if (lua.type(L, 1) != luaTable)
        return fail(L, "rooms must be a table");
    Blueprint plan;
    const auto count = lua.rawLength(L, 1);
    if (count > static_cast<std::size_t>(maxRooms))
        return fail(L, "too many rooms");
    for (std::size_t i = 1; i <= count; ++i) {
        if (lua.rawGetI(L, 1, static_cast<long long>(i)) != luaTable) {
            lua.setTop(L, -2);
            return fail(L, "room " + std::to_string(i) + " must be a table");
        }
        const int row = lua.getTop(L);
        bool ok = true;
        Room room;
        room.index = static_cast<int>(integerAt(L, row, 1, ok));
        room.shape = static_cast<int>(integerAt(L, row, 2, ok));
        room.stage = static_cast<int>(integerAt(L, row, 3, ok));
        room.type = static_cast<int>(integerAt(L, row, 4, ok));
        const auto variant = integerAt(L, row, 5, ok);
        bool seedOk = true;
        const auto seed = lua.rawLength(L, row) >= 6 ? integerAt(L, row, 6, seedOk) : 0;
        lua.setTop(L, -2);
        if (!ok || !seedOk || variant < 0 || variant > maxVariant || seed < 0 ||
            seed > 0xffffffffLL)
            return fail(L, "room " + std::to_string(i) + " needs integer index, shape, stage, " +
                               "type, variant and an optional seed");
        room.variant = static_cast<int>(variant);
        room.seed = static_cast<std::uint32_t>(seed);
        plan.rooms.push_back(room);
    }
    plan.start = lua.getTop(L) >= 2 ? static_cast<int>(lua.checkInteger(L, 2)) : 1;
    if (const auto problem = validate(plan.rooms, plan.start); !problem.empty())
        return fail(L, problem);
    if (!hook())
        return fail(L, "generator hook failed");
    log("blueprint rooms=" + std::to_string(plan.rooms.size()) +
        " start=" + std::to_string(plan.start));
    blueprint = std::move(plan);
    lua.pushBoolean(L, true);
    return 1;
}

void setInteger(lua_State* L, const char* key, long long value) {
    lua.pushInteger(L, value);
    lua.setField(L, -2, key);
}

int listRooms(lua_State* L) {
    const auto level = game();
    if (!level) {
        lua.pushBoolean(L, false);
        return 1;
    }
    const int count = std::clamp(at<int>(level, g::roomCount), 0, listSize);
    const auto* offsets = mapOffsets(level);
    lua.createTable(L, count, 0);
    for (int list = 0; list < count; ++list) {
        const auto descriptor = level + g::descriptors + static_cast<unsigned>(list) * d::size;
        const auto data = at<Address>(descriptor, d::data);
        const int dimension = at<int>(descriptor, d::dimension);
        lua.createTable(L, 0, 12);
        setInteger(L, "list", list);
        setInteger(L, "grid", at<int>(descriptor, d::gridIndex));
        setInteger(L, "safe", at<int>(descriptor, d::safeGridIndex));
        setInteger(L, "dimension", dimension);
        setInteger(L, "visited", at<int>(descriptor, d::visitedCount));
        setInteger(L, "doors", at<unsigned>(descriptor, d::allowedDoors));
        // Saved state sizes (records): entities kept on leaving, and floor effects such as craters.
        for (const auto& [key, offset] : {std::pair{"saved", d::savedEntities},
                                          std::pair{"effects", w::descriptorSavedEffects}}) {
            const auto begin = at<Address>(descriptor, offset);
            const auto end = at<Address>(descriptor, offset + 4);
            setInteger(L, key, end >= begin ? (end - begin) / layout::savedEntity::size : -1);
        }
        if (data) {
            setInteger(L, "shape", at<int>(data, c::shape));
            setInteger(L, "stage", at<int>(data, c::stage));
            setInteger(L, "type", at<int>(data, c::type));
            setInteger(L, "variant", at<int>(data, c::variant));
        }
        lua.createTable(L, 4, 0);
        int found = 0;
        if (dimension >= 0 && dimension < dimensionCount)
            for (int cell = 0; cell < cellCount; ++cell)
                if (offsets[dimension * cellCount + cell] == list) {
                    lua.pushInteger(L, cell);
                    lua.rawSetI(L, -2, ++found);
                }
        lua.setField(L, -2, "cells");
        lua.rawSetI(L, -2, list + 1);
    }
    lua.createTable(L, 0, 4);
    setInteger(L, "count", count);
    setInteger(L, "start", at<int>(level, g::startingRoom));
    setInteger(L, "built", built);
    setInteger(L, "cells",
               std::count_if(offsets, offsets + cellCount, [](int v) { return v >= 0; }));
    return 2;
}

int listTemplates(lua_State* L) {
    const auto stage = lua.checkInteger(L, 1), type = lua.checkInteger(L, 2);
    const auto shape = lua.checkInteger(L, 3);
    const auto level = game();
    if (!level || stage < 0 || stage >= static_cast<long long>(w::stageCount)) {
        lua.pushBoolean(L, false);
        return 1;
    }
    const auto config = roomConfig(level);
    const int mode = at<int>(level, g::difficulty) == 2 || at<int>(level, g::difficulty) == 3;
    const auto set = config + static_cast<unsigned>(stage) * w::stageStride + w::setOffset +
                     static_cast<unsigned>(mode) * w::setStride;
    if (!at<bool>(set, w::setLoaded))
        engine<LoadStage>(entry::roomConfigLoadStageBinary)(reinterpret_cast<void*>(config),
                                                            static_cast<int>(stage), mode);
    const auto configs = at<Address>(set, w::setConfigs);
    const auto total = at<unsigned>(set, w::setCount);
    lua.createTable(L, 0, 0);
    int n = 0;
    for (unsigned i = 0; configs && i < total; ++i) {
        const auto room = configs + i * c::size;
        if ((type && at<int>(room, c::type) != type) || (shape && at<int>(room, c::shape) != shape))
            continue;
        int npcs = 0, grids = 0;
        const auto spawns = at<Address>(room, w::configSpawns);
        const auto spawnCount = at<std::uint16_t>(room, w::configSpawnCount);
        for (unsigned s = 0; spawns && s < spawnCount; ++s) {
            const auto spawn = spawns + s * w::spawnSize;
            const auto entries = at<Address>(spawn, w::spawnEntries);
            const auto entryCount = at<std::uint8_t>(spawn, w::spawnEntryCount);
            for (unsigned e = 0; entries && e < entryCount; ++e) {
                const auto kind = at<unsigned>(entries + e * w::entrySize, w::entryType);
                if (kind >= 1000 || kind == 0)
                    ++grids;
                else if (kind >= 10)
                    ++npcs;
            }
        }
        lua.createTable(L, 0, 10);
        setInteger(L, "variant", at<int>(room, c::variant));
        setInteger(L, "type", at<int>(room, c::type));
        setInteger(L, "shape", at<int>(room, c::shape));
        setInteger(L, "subtype", at<int>(room, w::configSubtype));
        setInteger(L, "difficulty", at<int>(room, w::configDifficulty));
        lua.pushNumber(L, at<float>(room, w::configWeight));
        lua.setField(L, -2, "weight");
        setInteger(L, "doors", at<unsigned>(room, c::doors));
        setInteger(L, "spawns", spawnCount);
        setInteger(L, "npcs", npcs);
        setInteger(L, "grids", grids);
        setInteger(L, "width", at<std::uint8_t>(room, c::width));
        setInteger(L, "height", at<std::uint8_t>(room, c::height));
        lua.rawSetI(L, -2, ++n);
    }
    return 1;
}

int resetRoom(lua_State* L) {
    const auto index = lua.checkInteger(L, 1);
    const int args = lua.getTop(L);
    if (!switchOn())
        return fail(L, "switch world is off");
    if (runtime::replica())
        return fail(L, "only the authority resets rooms");
    const auto level = game();
    if (!level || index < 0 || index >= cellCount)
        return fail(L, "no such room");
    const auto descriptor = descriptorAt(static_cast<int>(index), 0);
    const auto old = descriptor ? at<Address>(descriptor, d::data) : 0;
    if (!old)
        return fail(L, "no such room");
    const int safe = at<int>(descriptor, d::safeGridIndex);
    const auto current = at<Address>(level, g::room);
    if (rooms::roomInUse(0, safe) ||
        (current && at<Address>(current, layout::room::descriptor) == descriptor))
        return fail(L, "room in use");
    Address replacement = old;
    if (args >= 4) {
        Room key;
        key.stage = static_cast<int>(lua.checkInteger(L, 2));
        key.type = static_cast<int>(lua.checkInteger(L, 3));
        key.variant = static_cast<int>(lua.checkInteger(L, 4));
        replacement = key.stage >= 0 && key.stage <= maxStage ? findTemplate(level, key) : 0;
        if (!replacement || at<int>(replacement, c::shape) != at<int>(old, c::shape))
            return fail(L, "template missing or of another shape");
    }
    const auto seed = args >= 5 ? lua.checkInteger(L, 5) : 0;
    if (seed < 0 || seed > 0xffffffffLL)
        return fail(L, "seed out of range");
    // The room's place on the floor survives; every run-time state goes back to a new
    // descriptor's (the engine's destructor then constructor on the same storage).
    const int grid = at<int>(descriptor, d::gridIndex), list = at<int>(descriptor, d::listIndex);
    const int dimension = at<int>(descriptor, d::dimension);
    const auto allowed = at<unsigned>(descriptor, d::allowedDoors);
    std::array<int, d::doorCount> doors{};
    for (unsigned i = 0; i < d::doorCount; ++i)
        doors[i] = at<int>(descriptor, d::doors + 4 * i);
    const auto display = at<unsigned>(descriptor, w::descriptorDisplayFlags);
    const auto red = at<unsigned>(descriptor, d::flags) & w::redRoomFlag;
    const auto delirium = at<int>(descriptor, w::descriptorDelirium);
    const auto group = at<int>(descriptor, w::descriptorGroup);
    std::array<std::uint32_t, w::descriptorSeedCount> seeds{};
    for (unsigned i = 0; i < seeds.size(); ++i)
        seeds[i] = at<std::uint32_t>(descriptor, d::seeds + 4 * i);
    auto* raw = reinterpret_cast<void*>(descriptor);
    engine<DescriptorCall>(entry::roomDescriptorDestruct)(raw);
    engine<DescriptorCall>(entry::roomDescriptorConstruct)(raw);
    at<int>(descriptor, d::gridIndex) = grid;
    at<int>(descriptor, d::safeGridIndex) = safe;
    at<int>(descriptor, d::listIndex) = list;
    at<int>(descriptor, d::dimension) = dimension;
    at<Address>(descriptor, d::data) = replacement;
    at<unsigned>(descriptor, d::allowedDoors) = allowed;
    for (unsigned i = 0; i < d::doorCount; ++i)
        at<int>(descriptor, d::doors + 4 * i) = doors[i];
    at<unsigned>(descriptor, w::descriptorDisplayFlags) = display;
    at<unsigned>(descriptor, d::flags) = red;
    at<int>(descriptor, w::descriptorDelirium) = delirium;
    at<int>(descriptor, w::descriptorGroup) = group;
    for (unsigned i = 0; i < seeds.size(); ++i)
        at<std::uint32_t>(descriptor, d::seeds + 4 * i) = seeds[i];
    if (seed > 0) {
        std::array<std::uint32_t, 4> rng{static_cast<std::uint32_t>(seed), w::roomSeedShifts[0],
                                         w::roomSeedShifts[1], w::roomSeedShifts[2]};
        engine<InitSeeds>(entry::roomDescriptorInitSeeds)(raw, rng.data());
    }
    log("room_reset index=" + std::to_string(safe) + " list=" + std::to_string(list) +
        " variant=" + std::to_string(at<int>(replacement, c::variant)) +
        (replacement != old ? " (new template)" : ""));
    lua.pushBoolean(L, true);
    return 1;
}

int retainMap(lua_State* L) {
    const auto level = game();
    if (!runtime::replica() || !switchOn() || !level || lua.type(L, 1) != luaTable) {
        lua.pushBoolean(L, false);
        return 1;
    }
    const auto indexField = lua.checkInteger(L, 2), dimensionField = lua.checkInteger(L, 3);
    auto* offsets = mapOffsets(level);
    std::vector<KeptRoom> kept;
    const auto count = lua.rawLength(L, 1);
    for (std::size_t i = 1; i <= count; ++i) {
        if (lua.rawGetI(L, 1, static_cast<long long>(i)) == luaTable) {
            const int row = lua.getTop(L);
            bool ok = true;
            const auto index = integerAt(L, row, indexField, ok);
            const auto dimension = integerAt(L, row, dimensionField, ok);
            if (ok && index >= 0 && index < cellCount && dimension >= 0 &&
                dimension < dimensionCount) {
                // The authority's layout was just registered: its descriptor (list index from the
                // cell table) holds the room's anchor and template, hence the cells it covers.
                KeptRoom room;
                room.dimension = static_cast<int>(dimension);
                room.list = offsets[room.dimension * cellCount + static_cast<int>(index)];
                if (room.list >= 0 && room.list < listSize) {
                    const auto descriptor =
                        level + g::descriptors + static_cast<unsigned>(room.list) * d::size;
                    const auto data = at<Address>(descriptor, d::data);
                    room.cells = cells(at<int>(descriptor, d::gridIndex),
                                       data ? at<int>(data, c::shape) : 0);
                    if (room.cells.empty())
                        room.cells.push_back(static_cast<int>(index));
                    kept.push_back(std::move(room));
                }
            }
        }
        lua.setTop(L, -2);
    }
    const auto result = retain(std::span<const int, listSize>(offsets, listSize), kept);
    bool changed = false;
    if (result.roomCount > 0) {
        for (const int position : result.cleared)
            offsets[position] = -1;
        auto& roomCount = at<int>(level, g::roomCount);
        changed = !result.cleared.empty() || roomCount > result.roomCount;
        roomCount = std::min(roomCount, result.roomCount);
    }
    if (changed) {
        // As native.map_refresh: the two minimap caches, then a redraw unless the map is open.
        for (const auto offset : g::mapCaches)
            engine<CacheCall>(entry::minimapCache)(reinterpret_cast<void*>(level + offset));
        if (at<int>(level, g::mapState) != 2) {
            at<int>(level, g::mapState) = 1;
            at<int>(level, g::mapTimer) = 2;
        }
        log("retain cleared=" + std::to_string(result.cleared.size()) +
            " rooms=" + std::to_string(at<int>(level, g::roomCount)));
    }
    lua.pushBoolean(L, true);
    lua.pushBoolean(L, changed);
    return 2;
}
int hideMinimap(lua_State* L) {
    const bool hidden = lua.getTop(L) >= 1 && lua.toBoolean(L, 1) != 0 && switchOn();
    minimapHidden().store(hidden, std::memory_order_relaxed);
    lua.pushBoolean(L, hidden);
    return 1;
}
int setHudPersonal(lua_State* L) {
    const bool personal = lua.getTop(L) >= 1 && lua.toBoolean(L, 1) != 0 && switchOn();
    hudPersonal().store(personal, std::memory_order_relaxed);
    lua.pushBoolean(L, personal);
    return 1;
}
} // namespace

bool bind(lua_State* L, lua::Module module) {
    if (!lua.load(module,
                  {lua::Symbol::pushClosure, lua::Symbol::setField, lua::Symbol::pushBoolean,
                   lua::Symbol::pushString, lua::Symbol::pushInteger, lua::Symbol::pushNumber,
                   lua::Symbol::checkInteger, lua::Symbol::getTop, lua::Symbol::setTop,
                   lua::Symbol::type, lua::Symbol::rawGetI, lua::Symbol::rawSetI,
                   lua::Symbol::rawLength, lua::Symbol::toInteger, lua::Symbol::createTable,
                   lua::Symbol::toBoolean}))
        return false;
    image = reinterpret_cast<Address>(GetModuleHandleW(nullptr));
    for (const auto& [key, function] :
         {std::pair<const char*, lua::Function>{"world_blueprint", setBlueprint},
          {"world_rooms", listRooms},
          {"world_templates", listTemplates},
          {"room_reset", resetRoom},
          {"world_retain", retainMap},
          {"world_minimap", hideMinimap},
          {"world_hud_personal", setHudPersonal}}) {
        lua.pushClosure(L, function, 0);
        lua.setField(L, -2, key);
    }
    return true;
}
} // namespace isaac::netfix::world
