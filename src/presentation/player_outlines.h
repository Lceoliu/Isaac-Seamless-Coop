#pragma once
#include "core/party.h"
#include <array>
#include <optional>

namespace isaac::presentation {
struct PlayerOutlineColor {
    float red, green, blue;
};
// Original multiplayer palette: P1 red, P2 blue, P3 yellow, P4 green.
// The renderer adds the same colour it multiplies by. Keep secondary channels
// low enough to preserve the hue on white costumes while lifting the bright
// channel on dark sprites. This does not change opacity or flash timing.
inline constexpr std::array<PlayerOutlineColor, party::maxPlayers> playerOutlineColors{{
    {227.f / 255, 30.f / 255, 30.f / 255},
    {40.f / 255, 103.f / 255, 235.f / 255},
    {228.f / 255, 197.f / 255, 16.f / 255},
    {42.f / 255, 207.f / 255, 60.f / 255},
    {236.f / 255, 95.f / 255, 15.f / 255},
    {141.f / 255, 57.f / 255, 231.f / 255},
    {18.f / 255, 206.f / 255, 172.f / 255},
    {232.f / 255, 54.f / 255, 142.f / 255},
    {89.f / 255, 184.f / 255, 237.f / 255},
    {231.f / 255, 133.f / 255, 88.f / 255},
}};
inline std::optional<unsigned> playerOutlineSlot(int slot, unsigned connected) {
    constexpr unsigned participants = (1u << playerOutlineColors.size()) - 1;
    connected &= participants;
    if (!connected || !(connected & (connected - 1)) || slot < 0 ||
        slot >= static_cast<int>(playerOutlineColors.size()) || !(connected & (1u << slot)))
        return {};
    return static_cast<unsigned>(slot);
}
} // namespace isaac::presentation
