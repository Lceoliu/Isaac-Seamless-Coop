#pragma once
#include "core/netfix/features.h"
#include <atomic>
#include <cstdint>

// Switch session_guard, the native half (the Lua half is src/netfix/lua/session_guard.lua): the
// game's own "Online Play" entry never tears down a join or a session of ours.
//
// The entry's row asks for official Online Play (frontend.cpp officialMenu); the request runs only
// when the game's main menu next updates (gameMenuUpdate), and running it disables our virtual
// input (input::leaveLan). On the owner's machine (outer docs/STEAM_PATH.md 9.2) the request waited
// while the game's own menu was busy and ran 14 ms after an accepted Steam invite had started our
// join: the guest's virtual input was gone and it never started loading. With the switch the
// request is dropped instead when our virtual input is on (a host, join or Steam room of ours
// started and was not closed) or when one of ours started after the request was made.
namespace isaac::netfix::session_guard {
class OfficialEntry {
    std::atomic<std::uint32_t> started{0}; // our virtual input switched on (each host or join)
    std::atomic<bool> live{false};         // our virtual input is on now
    std::uint32_t askedAt = 0;

  public:
    // Seam S102 (input.cpp setVirtualDevices, the common native backend).
    void virtualInput(bool on) {
        if (on && !live.exchange(true))
            started.fetch_add(1);
        else if (!on)
            live.store(false);
    }
    // Seam S103 (frontend.cpp officialMenu): the row asked for official Online Play.
    void asked() {
        askedAt = started.load();
    }
    // Seam S104 (frontend.cpp gameMenuUpdate): may the waiting request still run? `enabled` is the
    // switch (always true without it, the old behaviour).
    bool allowed(bool enabled) const {
        return !enabled || (!live.load() && started.load() == askedAt);
    }
};
inline OfficialEntry& officialEntry() {
    static OfficialEntry value;
    return value;
}
inline bool officialAllowed() {
    return officialEntry().allowed(switches().enabled(Feature::sessionGuard));
}
} // namespace isaac::netfix::session_guard
