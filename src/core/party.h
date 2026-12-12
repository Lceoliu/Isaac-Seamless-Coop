#pragma once
#include <cstdint>
#include <limits>

namespace isaac::party {
// Wire capacity and currently supported party size are deliberately distinct.
using SeatMask = std::uint16_t;
inline constexpr unsigned maxPlayers = 10;
static_assert(maxPlayers <= std::numeric_limits<SeatMask>::digits);
inline constexpr unsigned allPlayersMask = (1u << maxPlayers) - 1;
template <typename T> constexpr bool validSlot(T slot) {
    return slot >= 0 && slot < static_cast<T>(maxPlayers);
}
} // namespace isaac::party
