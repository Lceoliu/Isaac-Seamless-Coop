#pragma once
#include "core/netfix/features.h"
#include <chrono>
#include <cstdint>
#include <optional>
#include <span>
#include <vector>

// Capability negotiation ("caps", kind 0x01, reliable).
//
//   payload: u8 role | u8 count | count x (u8 name length | name | u16 version, big endian)
//
// The guest speaks first, once its own compatibility preflight has passed, and
// repeats until the host answers (the host may still be finishing its preflight
// and then drops our datagrams). The host answers every guest list with its own.
// A capability is effective on a guest only when both ends list it with the
// same version; the host sees which capabilities each guest has turned on.
// The result lasts for the connection: floor changes keep it, a reconnect
// creates a new connection and negotiates again.
namespace isaac::netfix::caps {
enum class Role : std::uint8_t { host, guest };
inline constexpr std::size_t maxEntries = 32, maxName = 32;
inline constexpr unsigned maxAttempts = 5;
inline constexpr auto retryInterval = std::chrono::milliseconds(1000);

struct List {
    Role role = Role::host;
    FeatureMask mask = 0; // Entries known to `catalog` with the same version.
    unsigned unknown = 0; // Entries with an unknown name or another version.
};

inline std::vector<std::uint8_t> encode(Role role, FeatureMask enabled,
                                        std::span<const FeatureInfo> catalog = features) {
    std::vector<std::uint8_t> bytes{static_cast<std::uint8_t>(role), 0};
    for (std::size_t i = 0; i < catalog.size() && i < maxEntries; ++i) {
        if (!(enabled & (FeatureMask{1} << i)))
            continue;
        const auto name = catalog[i].name;
        bytes.push_back(static_cast<std::uint8_t>(name.size()));
        bytes.insert(bytes.end(), name.begin(), name.end());
        bytes.push_back(static_cast<std::uint8_t>(catalog[i].version >> 8));
        bytes.push_back(static_cast<std::uint8_t>(catalog[i].version));
        ++bytes[1];
    }
    return bytes;
}

inline std::optional<List> decode(std::span<const std::uint8_t> bytes,
                                  std::span<const FeatureInfo> catalog = features) {
    if (bytes.size() < 2 || bytes[0] > static_cast<std::uint8_t>(Role::guest) ||
        bytes[1] > maxEntries)
        return {};
    List result{static_cast<Role>(bytes[0])};
    std::size_t at = 2;
    for (unsigned entry = 0; entry < bytes[1]; ++entry) {
        if (at >= bytes.size())
            return {};
        const std::size_t length = bytes[at++];
        if (!length || length > maxName || bytes.size() - at < length + 2)
            return {};
        const std::string_view name(reinterpret_cast<const char*>(bytes.data() + at), length);
        for (const char c : name)
            if (!((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '.' || c == '_'))
                return {};
        at += length;
        const auto version = static_cast<std::uint16_t>((bytes[at] << 8) | bytes[at + 1]);
        at += 2;
        bool known = false;
        for (std::size_t i = 0; i < catalog.size() && i < maxEntries; ++i)
            if (catalog[i].name == name && catalog[i].version == version) {
                result.mask |= FeatureMask{1} << i;
                known = true;
            }
        result.unknown += !known;
    }
    if (at != bytes.size())
        return {};
    return result;
}

// Network-thread state of one connection.
class Negotiation {
    using Clock = std::chrono::steady_clock;
    Role local = Role::host;
    FeatureMask enabled = 0;
    std::optional<FeatureMask> peer;
    unsigned attempts = 0;
    Clock::time_point nextAttempt{};
    bool answerDue = false;

  public:
    void start(Role role, FeatureMask localMask) {
        local = role;
        enabled = localMask;
    }
    Role role() const {
        return local;
    }
    const std::optional<FeatureMask>& heard() const {
        return peer;
    }
    // A guest whose list was not answered tries again after a generation change.
    void fenceChanged() {
        if (local == Role::guest && !peer)
            attempts = 0;
    }
    // False when the list must be dropped (same role, i.e. a protocol error).
    bool receive(const List& list) {
        if (list.role == local)
            return false;
        peer = list.mask;
        answerDue = local == Role::host;
        return true;
    }
    // The list to send now, if any.
    std::optional<std::vector<std::uint8_t>> poll(Clock::time_point now,
                                                  std::span<const FeatureInfo> catalog = features) {
        if (answerDue) {
            answerDue = false;
            return encode(local, enabled, catalog);
        }
        if (local == Role::guest && !peer && attempts < maxAttempts && now >= nextAttempt) {
            ++attempts;
            nextAttempt = now + retryInterval;
            return encode(local, enabled, catalog);
        }
        return {};
    }
};
} // namespace isaac::netfix::caps
