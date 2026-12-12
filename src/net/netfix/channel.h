#pragma once
#include "core/party.h"
#include "net/netfix/link.h"
#include <array>
#include <optional>

// Main-thread view of the netfix links of one session. The host has one link
// per guest seat (slots 1..maxPlayers-1); a guest has exactly one link, to the host, which
// it addresses as slot 0. Nothing here touches sockets or ENet.
namespace isaac::netfix {
struct Route {
    bool host = false;
    std::array<Link*, party::maxPlayers> links{};
};
struct Received {
    unsigned slot = 0;
    Frame frame;
};

inline Link* linkFor(const Route& route, unsigned slot) {
    if (slot >= route.links.size() || (route.host ? slot == 0 : slot != 0))
        return nullptr;
    return route.links[slot];
}

inline SendResult send(const Route& route, unsigned slot, std::uint8_t kind,
                       std::span<const std::uint8_t> payload, bool reliable,
                       Clock::time_point now) {
    if (slot >= route.links.size() || (route.host ? slot == 0 : slot != 0))
        return SendResult::badSlot;
    auto* link = route.links[slot];
    return link ? link->send(kind, payload, reliable, now) : SendResult::inactive;
}

// The script (Lua) entry. Experimental kinds (0xf0-0xfe) are refused unless the local
// switch experimental_kinds is on; the refusal is counted on the addressed link.
inline SendResult scriptSend(const Route& route, unsigned slot, std::uint8_t kind,
                             std::span<const std::uint8_t> payload, bool reliable,
                             Clock::time_point now) {
    if (!kinds::experimental(kind) || switches().enabled(Feature::experimentalKinds))
        return send(route, slot, kind, payload, reliable, now);
    if (slot >= route.links.size() || (route.host ? slot == 0 : slot != 0))
        return SendResult::badSlot;
    if (auto* link = route.links[slot])
        link->refuseExperimental();
    return SendResult::experimentalOff;
}

// Whether a capability is in effect. A guest needs its own switch and the
// host's announcement. The host answers for itself without a slot, and for a
// guest seat with one (both switches on). A local permission (localOnly) needs
// only the local switch.
inline bool effective(const Route& route, Feature feature, std::optional<unsigned> slot = {}) {
    if (!switches().enabled(feature))
        return false;
    if ((route.host && !slot) || (localOnly & bit(feature)))
        return true;
    const auto* link = linkFor(route, route.host ? *slot : 0);
    const auto peer = link ? link->peerFeatures() : std::nullopt;
    return peer && (*peer & bit(feature)) && (*peer & bit(Feature::channel));
}

// Whether the peer listed a capability on this connection, regardless of the local switch: a guest
// asks about its host (no slot), the host about the guest in a seat. A host without a slot has no
// peer to ask (false). Used by the guest half of a host-only role (dedicated_host): a stock guest
// acts on what its host announced without enabling the host's switch itself.
inline bool announced(const Route& route, Feature feature, std::optional<unsigned> slot = {}) {
    if (route.host && !slot)
        return false;
    const auto* link = linkFor(route, route.host ? *slot : 0);
    const auto peer = link ? link->peerFeatures() : std::nullopt;
    return peer && (*peer & bit(feature)) && (*peer & bit(Feature::channel));
}

// Takes waiting messages from all links in turn, so one busy seat cannot starve the others.
class Inbox {
    unsigned next = 0;

  public:
    std::optional<Received> take(const Route& route) {
        for (unsigned step = 0; step < route.links.size(); ++step) {
            const auto slot = (next + step) % route.links.size();
            auto* link = linkFor(route, slot);
            if (!link)
                continue;
            if (auto frame = link->take()) {
                next = (slot + 1) % route.links.size();
                return Received{slot, std::move(*frame)};
            }
        }
        return {};
    }
};
} // namespace isaac::netfix
