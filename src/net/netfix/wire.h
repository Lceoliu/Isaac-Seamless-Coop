#pragma once
#include "net/datagram_protocol.h"
#include <cstddef>
#include <cstdint>
#include <span>
#include <vector>

// netfix transport framing. Our datagrams use their own envelope kind and two
// ENet channels of their own; upstream message types, protocol version and
// envelopes are untouched.
//
//   u8 envelope (0x40) | u32 fence (big endian) | u8 namespace version | u8 kind | payload
namespace isaac::netfix::wire {
inline constexpr std::uint8_t envelope = 0x40;
inline constexpr std::uint8_t version = 1;
inline constexpr std::uint8_t upstreamChannels = 5, extraChannels = 2;
inline constexpr std::uint8_t unreliableChannel = upstreamChannels,
                              reliableChannel = upstreamChannels + 1;
inline constexpr std::size_t headerSize = 1 + 4 + 1 + 1;
// One unreliable frame always fits a single ENet datagram (no fragments).
inline constexpr std::size_t maxUnreliablePayload = 1000, maxReliablePayload = 2048;

// The upstream channel count (seam S02) is the only place that knows about us.
static_assert(lan::datagram::channelCount == upstreamChannels + extraChannels);
static_assert(lan::datagram::detailChannel + 1 == unreliableChannel);
// Upstream appends envelope kinds from 9; 0x40 stays clear of that sequence.
static_assert(static_cast<std::uint8_t>(lan::datagram::Envelope::delivered) < envelope);

constexpr bool ours(std::uint8_t channel) {
    return channel == unreliableChannel || channel == reliableChannel;
}
constexpr std::size_t maxPayload(bool reliable) {
    return reliable ? maxReliablePayload : maxUnreliablePayload;
}

enum class Error { none, truncated, envelope, version, oversized };
struct Decoded {
    Error error = Error::none;
    std::uint32_t fence = 0;
    std::uint8_t kind = 0;
    std::span<const std::uint8_t> payload;
};

inline std::vector<std::uint8_t> encode(std::uint32_t fence, std::uint8_t kind,
                                        std::span<const std::uint8_t> payload) {
    std::vector<std::uint8_t> bytes;
    bytes.reserve(headerSize + payload.size());
    bytes.push_back(envelope);
    for (int shift = 24; shift >= 0; shift -= 8)
        bytes.push_back(static_cast<std::uint8_t>(fence >> shift));
    bytes.push_back(version);
    bytes.push_back(kind);
    bytes.insert(bytes.end(), payload.begin(), payload.end());
    return bytes;
}

// `reliable` selects the payload limit of the channel the datagram arrived on.
inline Decoded decode(std::span<const std::uint8_t> packet, bool reliable) {
    Decoded result;
    if (packet.size() < headerSize) {
        result.error = Error::truncated;
        return result;
    }
    if (packet[0] != envelope) {
        result.error = Error::envelope;
        return result;
    }
    for (std::size_t i = 1; i < 5; ++i)
        result.fence = (result.fence << 8) | packet[i];
    if (packet[5] != version) {
        result.error = Error::version;
        return result;
    }
    result.kind = packet[6];
    result.payload = packet.subspan(headerSize);
    if (result.payload.size() > maxPayload(reliable))
        result.error = Error::oversized;
    return result;
}
} // namespace isaac::netfix::wire
