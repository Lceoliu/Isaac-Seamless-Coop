#pragma once
#include "core/party.h"
#include <bit>
#include <optional>

// netfix roster view (outer docs/DESIGN_UI.md section 3.1): which seats the players see, how they
// are numbered and which seats make up "everyone". On a dedicated host (switch `dedicated_host`)
// seat 0 is the server, not a player: it has no card, number, colour, HUD panel, minimap dot or
// vote, and the first person is P1. Everywhere else nothing is hidden and every answer is
// upstream's.
//
// The hidden mask (one bit per seat) comes from `source`, which src/netfix/lua_binding.cpp sets
// when it registers native.netfix: the host hides seat 0 when its own switch is on; a guest hides
// it when its host announced dedicated_host on the netfix channel (net/netfix/channel.h announced).
// No source (offline tests, tools) = nothing hidden. Lua asks the same source through
// native.netfix.hidden_seats() (src/netfix/lua/roster.lua), so both languages give one answer.
namespace isaac::netfix::roster {
inline unsigned (*source)() = nullptr;
inline unsigned hidden() {
    return source ? source() & party::allPlayersMask : 0u;
}
// The host's own answer, for code that already knows it hosts (net/session.cpp).
constexpr unsigned hostHidden(bool dedicated) {
    return dedicated ? 1u : 0u;
}

constexpr bool shown(int seat, unsigned hidden) {
    return party::validSlot(seat) && !(hidden & (1u << seat));
}
// A valid seat that is hidden (an invalid one is not: callers skip only what the roster hides).
constexpr bool isHidden(int seat, unsigned hidden) {
    return party::validSlot(seat) && (hidden & (1u << seat));
}
// "Everyone": the seats of `mask` that are shown (votes, barriers, gathering, the HUD's head
// count).
constexpr unsigned members(unsigned mask, unsigned hidden) {
    return mask & ~hidden;
}
// The player number a seat shows (P1 = 1); 0 for a hidden or invalid seat. Nothing hidden: seat
// + 1.
constexpr int number(int seat, unsigned hidden) {
    if (!shown(seat, hidden))
        return 0;
    return seat + 1 - std::popcount(hidden & ((1u << seat) - 1u));
}
// The seat shown at position `index` (0 = P1); -1 when there is none.
constexpr int seatAt(int index, unsigned hidden) {
    if (index < 0)
        return -1;
    for (int seat = 0; seat < static_cast<int>(party::maxPlayers); ++seat)
        if (shown(seat, hidden) && index-- == 0)
            return seat;
    return -1;
}
// The colour / palette position of a seat (P1's colour = 0); unchanged when the seat is hidden.
constexpr unsigned colorIndex(unsigned seat, unsigned hidden) {
    const int value = number(static_cast<int>(seat), hidden);
    return value > 0 ? static_cast<unsigned>(value - 1) : seat;
}
constexpr std::optional<unsigned> colorIndex(std::optional<unsigned> seat, unsigned hidden) {
    return seat ? std::optional<unsigned>(colorIndex(*seat, hidden)) : std::nullopt;
}

// The live answers (seams in engine and presentation code).
inline bool isHidden(int seat) {
    return isHidden(seat, hidden());
}
inline unsigned members(unsigned mask) {
    return members(mask, hidden());
}
inline std::optional<unsigned> colorIndex(std::optional<unsigned> seat) {
    return colorIndex(seat, hidden());
}
inline unsigned colorIndex(unsigned seat) {
    return colorIndex(seat, hidden());
}
inline unsigned colorOf(int seat) {
    return seat >= 0 ? colorIndex(static_cast<unsigned>(seat), hidden()) : 0u;
}
// A final fight's gathering (rooms.cpp): some shown seat of `connected` is missing from `audience`.
inline bool partyMissing(unsigned audience, unsigned connected) {
    const auto party = members(connected, hidden());
    return (audience & party) != party;
}
} // namespace isaac::netfix::roster
