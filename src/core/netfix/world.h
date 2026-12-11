#pragma once
#include <algorithm>
#include <array>
#include <atomic>
#include <cstdint>
#include <span>
#include <string>
#include <utility>
#include <vector>

// netfix switch `world`: the instanced world's portable rules (no game memory, no hooks).
//
// A blueprint is the whole room list of the next floors this end generates: every room names its
// anchor cell on the 13x13 floor grid (the top-left cell of its shape, the descriptor's GridIndex),
// its shape (RoomShape 1-12) and the template the engine looks up by stage, type and variant
// (RoomConfig::GetRoomByStageTypeAndVariant), plus an optional seed. The native side
// (src/netfix/world) places them with the engine's own Level::place_room instead of the random
// generator; this header decides whether a blueprint is acceptable and what a replica keeps of
// its own map.
//
// Contract of an acceptable blueprint (validate()):
//   * 1..maxRooms rooms, all inside the grid, no cell used twice;
//   * no two rooms share an edge (diagonal contact is fine): the engine's door pass then finds no
//     neighbour, so every room has no door at all (REPENTOGON's AllowNoNeighbors placement);
//   * the start room is one of the list (1-based position), the floor's first loaded room.
namespace isaac::netfix::world {
inline constexpr int gridSide = 13, cellCount = gridSide * gridSide;
inline constexpr int dimensionCount = 3, listSize = dimensionCount * cellCount; // 507
inline constexpr int minShape = 1, maxShape = 12;
inline constexpr int maxRooms = 64;
inline constexpr int maxStage = 36; // RoomConfig holds 37 stages (0 = special rooms)
inline constexpr int maxType = 30;  // RoomType up to ROOM_DEATHMATCH
inline constexpr int maxVariant = 0x7fffffff;

struct Room {
    int index = -1; // anchor cell, row * 13 + column
    int shape = 0;
    int stage = 0, type = 0, variant = 0;
    std::uint32_t seed = 0; // 0: derived from the floor's generator seed (roomSeed)
};

// Cells (row * 13 + column) a shape covers when anchored at `index`; empty when it leaves the
// grid or the shape is unknown. Same cell offsets as LevelGenerator::get_room_placement_offsets.
inline std::vector<int> cells(int index, int shape) {
    if (index < 0 || index >= cellCount || shape < minShape || shape > maxShape)
        return {};
    static constexpr std::array<std::array<int, 4>, maxShape + 1> offsets{{
        {-1, -1, -1, -1}, // unused
        {0, -1, -1, -1},  // 1x1
        {0, -1, -1, -1},  // IH
        {0, -1, -1, -1},  // IV
        {0, 13, -1, -1},  // 1x2
        {0, 13, -1, -1},  // IIV
        {0, 1, -1, -1},   // 2x1
        {0, 1, -1, -1},   // IIH
        {0, 1, 13, 14},   // 2x2
        {1, 13, 14, -1},  // LTL (the anchor itself is the empty corner)
        {0, 13, 14, -1},  // LTR
        {0, 1, 14, -1},   // LBL
        {0, 1, 13, -1},   // LBR
    }};
    const int column = index % gridSide, row = index / gridSide;
    const bool wide = shape >= 6, tall = shape == 4 || shape == 5 || shape >= 8;
    if (column + (wide ? 1 : 0) >= gridSide || row + (tall ? 1 : 0) >= gridSide)
        return {};
    std::vector<int> out;
    for (const int offset : offsets[static_cast<std::size_t>(shape)])
        if (offset >= 0)
            out.push_back(index + offset);
    return out;
}

// The descriptor's SafeGridIndex for a room anchored at `index`: the anchor, except the L shape
// whose top-left cell is empty (LTL: one to the right), as Level::place_room sets it.
inline int safeIndex(int index, int shape) {
    return shape == 9 ? index + 1 : index;
}

// Empty when acceptable, else the first problem in words.
inline std::string validate(const std::vector<Room>& rooms, int start) {
    if (rooms.empty() || rooms.size() > static_cast<std::size_t>(maxRooms))
        return "room count must be 1.." + std::to_string(maxRooms);
    if (start < 1 || start > static_cast<int>(rooms.size()))
        return "start must name a room of the list (1-based)";
    std::array<int, cellCount> owner{};
    owner.fill(-1);
    for (std::size_t i = 0; i < rooms.size(); ++i) {
        const auto& room = rooms[i];
        const auto where = "room " + std::to_string(i + 1) + ": ";
        if (room.stage < 0 || room.stage > maxStage || room.type < 1 || room.type > maxType ||
            room.variant < 0)
            return where + "stage, type or variant out of range";
        const auto covered = cells(room.index, room.shape);
        if (covered.empty())
            return where + "shape or anchor outside the 13x13 grid";
        for (const int cell : covered) {
            if (owner[static_cast<std::size_t>(cell)] >= 0)
                return where + "overlaps room " +
                       std::to_string(owner[static_cast<std::size_t>(cell)] + 1);
            owner[static_cast<std::size_t>(cell)] = static_cast<int>(i);
        }
    }
    for (int cell = 0; cell < cellCount; ++cell) {
        const int mine = owner[static_cast<std::size_t>(cell)];
        if (mine < 0)
            continue;
        const int column = cell % gridSide;
        const int right = column + 1 < gridSide ? owner[static_cast<std::size_t>(cell + 1)] : -1;
        const int below =
            cell + gridSide < cellCount ? owner[static_cast<std::size_t>(cell + gridSide)] : -1;
        for (const int other : {right, below})
            if (other >= 0 && other != mine)
                return "rooms " + std::to_string(std::min(mine, other) + 1) + " and " +
                       std::to_string(std::max(mine, other) + 1) + " share an edge";
    }
    return {};
}

// A room's seed when the blueprint gives none: a xorshift of the floor generator's seed and the
// room's position, never 0 (the engine traps on a zero room seed).
inline std::uint32_t roomSeed(std::uint32_t floorSeed, int position) {
    std::uint32_t x = floorSeed ^ (0x9e3779b9u * static_cast<std::uint32_t>(position + 1));
    x ^= x << 13;
    x ^= x >> 17;
    x ^= x << 5;
    return x ? x : 0x6d2b79f5u;
}

// Local display flag (native.netfix.world_minimap): while set, the engine's minimap - the small one
// and the map button's large one - is not drawn on this end (seam S136 in
// engine/versions/common/minimap.cpp). Main thread only; nothing on the wire.
inline std::atomic<bool>& minimapHidden() {
    static std::atomic<bool> hidden{false};
    return hidden;
}

// Local display flag (native.netfix.world_hud_personal): while set, the engine's HUD is this end's
// own - no team panels, the local player in the single-player layout - exactly as upstream shows it
// with more than four seats (seam S138 in engine/versions/common/player_hud.h, so every caller of
// localOnly follows: team HUD, crafting HUD, the panel anchors of ui.lua). Main thread only;
// nothing on the wire.
inline std::atomic<bool>& hudPersonal() {
    static std::atomic<bool> personal{false};
    return personal;
}

// Replica side: `offsets` is the native cell -> list-index table of all three dimensions (-1 =
// no room), after the authority's room layouts were registered. A replica generates its floor
// itself, so cells of its own rooms survive the registration and may even name a list index the
// authority reused for a room elsewhere. `kept` are the authority's rooms: dimension, list index
// and the cells that room covers. Every cell that is not one of a kept room's own cells is cleared.
// Returns the cleared positions and the room count the kept rooms need (highest kept list index +
// 1, 0 when none).
struct KeptRoom {
    int dimension = 0, list = -1;
    std::vector<int> cells;
};
struct Retained {
    std::vector<int> cleared; // positions in `offsets`
    int roomCount = 0;
};
inline Retained retain(std::span<const int, listSize> offsets, const std::vector<KeptRoom>& kept) {
    std::array<int, listSize> owner{};
    owner.fill(-1);
    Retained out;
    for (const auto& room : kept) {
        if (room.dimension < 0 || room.dimension >= dimensionCount || room.list < 0 ||
            room.list >= listSize)
            continue;
        out.roomCount = std::max(out.roomCount, room.list + 1);
        for (const int cell : room.cells)
            if (cell >= 0 && cell < cellCount)
                owner[static_cast<std::size_t>(room.dimension * cellCount + cell)] = room.list;
    }
    for (int position = 0; position < listSize; ++position) {
        const int list = offsets[static_cast<std::size_t>(position)];
        if (list >= 0 && owner[static_cast<std::size_t>(position)] != list)
            out.cleared.push_back(position);
    }
    return out;
}
} // namespace isaac::netfix::world
