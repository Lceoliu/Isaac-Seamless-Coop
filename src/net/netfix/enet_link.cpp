#include "net/netfix/link.h"
#include <enet/enet.h>

namespace isaac::netfix {
namespace {
// An unreliable frame must leave as one datagram: larger unreliable ENet packets
// without UNRELIABLE_FRAGMENT would silently become reliable fragments. Same
// fragment budget as udp_io.cpp: host MTU minus checksum, ENet header and command.
static_assert(wire::headerSize + wire::maxUnreliablePayload <=
              lan::datagram::mtu - sizeof(enet_uint32) - sizeof(ENetProtocolHeader) -
                  sizeof(ENetProtocolSendFragment) - sizeof(enet_uint32));

struct PeerSink final : Sink {
    ENetPeer* peer;
    explicit PeerSink(ENetPeer* value) : peer(value) {}
    bool send(std::uint8_t channel, std::span<const std::uint8_t> bytes, bool reliable) override {
        // Unreliable frames use ENet's sequenced unreliable delivery on our own
        // channel. Unsequenced packets would advance the peer-wide unsequenced
        // window that upstream aligns its world shards to.
        auto* packet = enet_packet_create(bytes.data(), bytes.size(),
                                          reliable ? ENET_PACKET_FLAG_RELIABLE : 0);
        if (!packet)
            return false;
        if (enet_peer_send(peer, channel, packet)) {
            enet_packet_destroy(packet);
            return false;
        }
        return true;
    }
};
} // namespace

bool receive(Link& link, std::span<const std::uint8_t> packet, std::uint8_t channel,
             bool compatible, bool authority, std::uint32_t fence) {
    return link.receive(packet, channel, compatible, authority, fence, Clock::now());
}

void service(Link& link, _ENetPeer* peer, bool authority, std::uint32_t fence, bool closing) {
    PeerSink sink(peer);
    link.service(authority, fence, closing, Clock::now(), sink);
}
} // namespace isaac::netfix
