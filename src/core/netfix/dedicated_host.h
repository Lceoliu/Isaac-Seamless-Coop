#pragma once
#include "core/netfix/features.h"
#include "core/netfix/roster.h" // the seams that include this header also ask the roster view
#include <cstdint>
#include <optional>

// netfix switch `dedicated_host` (outer docs/DESIGN_SERVER.md section 11): the host process runs as
// an unattended server. Seat 0 is nobody; the people are the guests. This header holds the portable
// decisions the C++ seams need; the Lua side lives in src/netfix/lua/dedicated_host.lua.
//
// The switch is announced in the caps message: a guest learns that its host is dedicated (and then
// accepts the way back to the lobby after a game over, seam S54). Nothing else goes on the wire.
namespace isaac::netfix::dedicated {
// The host's own switch.
inline bool enabled() {
    return switches().enabled(Feature::dedicatedHost);
}

// Where a guest coming back from dormancy (rooms.cpp setConnected) is placed.
//   seat0: upstream, next to seat 0's player (+12 x)
//   own:   its own room and position when it went dormant (that room is still loaded)
//   guest: next to the first connected guest (+12 x), when its own room is gone
enum class ReturnPlace : std::uint8_t { seat0, own, guest };
constexpr ReturnPlace chooseReturn(bool dedicated, bool ownRoomLoaded, bool guestAvailable) {
    if (!dedicated)
        return ReturnPlace::seat0;
    if (ownRoomLoaded)
        return ReturnPlace::own;
    return guestAvailable ? ReturnPlace::guest : ReturnPlace::seat0;
}

// Upstream ends the session after a game over (net/session.cpp Session::returnToLobby and the
// host's returnLobby handler refuse ending::gameOver); a victory goes back to the lobby. A
// dedicated host goes back to the lobby after either, so the next run can start without anyone at
// the host.
//   host:  its own switch
//   guest: its host announced dedicated_host on the netfix channel (the guest's own switch is not
//          needed: it is a host role). A guest without the channel, or an older build, does what
//          upstream does: it leaves the session, and the host continues without it.
constexpr bool hostAnnounced(std::optional<FeatureMask> hostFeatures) {
    return hostFeatures && (*hostFeatures & bit(Feature::dedicatedHost)) &&
           (*hostFeatures & bit(Feature::channel));
}
inline bool lobbyAfterGameOver(bool hosting, std::optional<FeatureMask> hostFeatures) {
    return hosting ? enabled() : hostAnnounced(hostFeatures);
}
} // namespace isaac::netfix::dedicated
