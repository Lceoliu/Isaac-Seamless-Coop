#pragma once
#include <array>
#include <atomic>
#include <cstdint>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

// netfix runtime switches. Every capability has one switch in the [features]
// section of netfix.ini; a missing file, section or key means off (a product
// installation fills what the player's file does not name from the shipped
// switches, withProductDefaults below). With every switch off no netfix module
// registers a callback or sends a byte.
namespace isaac::netfix {
// experimentalKinds: Lua may send the experimental kinds 0xf0-0xfe (net/netfix/kinds.h).
// diagnostics: the lab timing trace (core/netfix/diag.h), written locally on each side.
// Both are local permissions only; they add nothing to the wire.
// victimHits: experiment v0, hostile projectiles decided on the victim's screen (netfix/README.md);
// announced, in effect only when both ends list it.
// hostHalfInput: the host's own player reads its current controls in the native half-frame update
// instead of the last simulation step's (netfix/host_half_input.h); local only, nothing on the
// wire.
// victimContact: enemy body contact decided on the victim's screen (outer DESIGN_FEEL 2.15);
// announced, in effect only when both ends list it.
// dedicatedHost: the host runs as an unattended server (core/netfix/dedicated_host.h); announced so
// a guest knows its host is dedicated, everything else is host-side. Version 2: the server's name
// (kind 0x81) and the "starting now" state of the lobby countdown (kind 0x80).
// ui: our screens (outer docs/DESIGN_UI.md sections 4.1, 4.3, 4.4, 4.5: string table and language,
// online page, connecting and failures, lobby, the run's labels, strips, votes, pause, chat and
// minimap marks); display only, local, nothing on the wire.
// steamInvites: a Steam join request (invite, friend's "Join game", +connect_lobby at start-up) for
// an Isaac LAN room is kept from the game's own Online Play (core/netfix/steam_invites.h); local.
// sessionGuard: the game's own Online Play entry never tears down a join or session of ours, and a
// guest that cannot start loading says why at once instead of waiting for the host's timeout
// (netfix/session_guard.h); local.
// autochess: the experimental round based duel mode (core/netfix/autochess.h): its built-in
// challenge exists only with this switch; announced, and the host sends a guest the mode's display
// data only when both ends list it (kind 0x82 autochess_view, src/netfix/lua/autochess/init.lua).
// Version 2: the display data moved from the experimental kind 0xf0 to 0x82. Version 3: display
// data format 2 (shop level, experience, income preview, down flags). Version 6 (U4): every seat's
// collectibles and character (kind 0x84 autochess_holdings, src/netfix/lua/autochess/holdings.lua)
// and display data with the characters and coins (view.lua). world: the instanced world
// (src/netfix/world/world.h, core/netfix/world.h): floors built from a blueprint with the engine's
// world: the instanced world
// (src/netfix/world/world.h, core/netfix/world.h): floors built from a blueprint with the engine's
// own room placement, room reset; announced, and a guest drops the map cells of rooms its host does
// not have only when both ends list it (seam S134). Version 2: the host sends the blueprint (kind
// 0x83 world_blueprint) and a guest builds the same floors itself.
// wanTransport: WAN transport & wire optimizations (core/netfix/wan_transport.h):
// separate/unwrapped stable prefix so delta framing stays active, dependency deduplication,
// jitter-aware pacing, adaptive shard parity, larger UDP socket buffers & bulk chunk throttling,
// and reduced idle applied cadence; announced, in effect when both ends list it (with local tuning
// active on enabled endpoints). fastPublish: opts dedicated hosts into the headless rendering
// policy. dedicatedIsolation: dedicated-session guest isolation; announced, in effect when both
// ends list it. steamIce: enables SteamNetworkingSockets native ICE direct P2P (Private | Public,
// ICE_Penalty = 0) with automatic SDR relay fallback; local only.
enum class Feature : std::uint8_t {
    channel,
    experimentalKinds,
    diagnostics,
    victimHits,
    hostHalfInput,
    victimContact,
    dedicatedHost,
    ui,
    steamInvites,
    sessionGuard,
    modeHud,
    world,
    wanTransport,
    fastPublish,
    dedicatedIsolation,
    steamIce
};
struct FeatureInfo {
    std::string_view name;
    std::uint16_t version; // Changes whenever the capability's wire behaviour changes.
};
// Indexed by Feature. Append only; never reuse a retired position.
inline constexpr std::array<FeatureInfo, 16> features{{{"channel", 1},
                                                       {"experimental_kinds", 1},
                                                       {"diagnostics", 1},
                                                       {"victim_hits", 4},
                                                       {"host_half_input", 1},
                                                       {"victim_contact", 1},
                                                       {"dedicated_host", 2},
                                                       {"ui", 1},
                                                       {"steam_invites", 1},
                                                       {"session_guard", 1},
                                                       {"mode_hud", 1},
                                                       {"world", 2},
                                                       {"wan_transport", 1},
                                                       {"fast_publish", 1},
                                                       {"dedicated_isolation", 1},
                                                       {"steam_ice", 1}}};
using FeatureMask = std::uint32_t;
static_assert(features.size() <= 32, "FeatureMask holds at most 32 capabilities");
// Names travel in the caps message: 1-32 characters of [a-z0-9._], all distinct.
constexpr bool validCatalog() {
    for (std::size_t i = 0; i < features.size(); ++i) {
        const auto name = features[i].name;
        if (name.empty() || name.size() > 32)
            return false;
        for (const char c : name)
            if (!((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '.' || c == '_'))
                return false;
        for (std::size_t j = i + 1; j < features.size(); ++j)
            if (features[j].name == name)
                return false;
    }
    return true;
}
static_assert(validCatalog(), "netfix feature catalog: invalid or repeated name");

constexpr FeatureMask bit(Feature feature) {
    return FeatureMask{1} << static_cast<unsigned>(feature);
}
// Local permissions: never listed in the caps message; in effect whenever the local switch is on.
inline constexpr FeatureMask localOnly =
    bit(Feature::experimentalKinds) | bit(Feature::diagnostics) | bit(Feature::hostHalfInput) |
    bit(Feature::ui) | bit(Feature::steamInvites) | bit(Feature::sessionGuard) |
    bit(Feature::fastPublish) | bit(Feature::steamIce);
// The part of a switch mask that is announced to the peer.
constexpr FeatureMask announced(FeatureMask enabled) {
    return enabled & ~localOnly;
}
inline std::optional<Feature> findFeature(std::string_view name) {
    for (std::size_t i = 0; i < features.size(); ++i)
        if (features[i].name == name)
            return static_cast<Feature>(i);
    return {};
}

// Process-wide switch state. Written once at start-up (or by a test), read by
// the main thread and the network thread.
class Switches {
    std::atomic<FeatureMask> mask{0};

  public:
    void set(FeatureMask value) {
        mask.store(value, std::memory_order_release);
    }
    FeatureMask enabled() const {
        return mask.load(std::memory_order_acquire);
    }
    bool enabled(Feature feature) const {
        return (enabled() & bit(feature)) != 0;
    }
};
inline Switches& switches() {
    static Switches value;
    return value;
}

struct ParsedSwitches {
    FeatureMask enabled = 0;
    // Switches the file names in [features] (with any value, valid or not).
    FeatureMask written = 0;
    std::vector<std::string> warnings;
};
// Reads the [features] section: "<name> = true|false". Comments start with ';'
// or '#'. Anything unknown is reported as a warning and leaves the switch off.
inline ParsedSwitches parseSwitches(std::string_view source) {
    constexpr auto trim = [](std::string_view s) {
        const auto begin = s.find_first_not_of(" \t\r");
        return begin == s.npos ? std::string_view{}
                               : s.substr(begin, s.find_last_not_of(" \t\r") - begin + 1);
    };
    ParsedSwitches result;
    if (source.starts_with("\xef\xbb\xbf"))
        source.remove_prefix(3);
    std::string_view section;
    FeatureMask seen = 0;
    for (unsigned line = 1; !source.empty(); ++line) {
        const auto end = source.find('\n');
        const auto text = trim(source.substr(0, end));
        source = end == source.npos ? std::string_view{} : source.substr(end + 1);
        const auto where = "line " + std::to_string(line) + ": ";
        if (text.empty() || text.front() == ';' || text.front() == '#')
            continue;
        if (text.front() == '[') {
            if (text.back() != ']') {
                result.warnings.push_back(where + "malformed section header");
                section = {};
                continue;
            }
            section = trim(text.substr(1, text.size() - 2));
            if (section != "features")
                result.warnings.push_back(where + "unknown section [" + std::string(section) + "]");
            continue;
        }
        const auto equals = text.find('=');
        if (equals == text.npos) {
            result.warnings.push_back(where + "expected key = value");
            continue;
        }
        if (section != "features")
            continue;
        const auto key = trim(text.substr(0, equals));
        const auto value = trim(text.substr(equals + 1));
        const auto feature = findFeature(key);
        if (!feature) {
            result.warnings.push_back(where + "unknown feature " + std::string(key));
            continue;
        }
        if (seen & bit(*feature))
            result.warnings.push_back(where + "repeated feature " + std::string(key));
        seen |= bit(*feature);
        result.written |= bit(*feature);
        if (value == "true")
            result.enabled |= bit(*feature);
        else if (value == "false")
            result.enabled &= ~bit(*feature);
        else {
            result.enabled &= ~bit(*feature);
            result.warnings.push_back(where + "expected true or false for " + std::string(key));
        }
    }
    return result;
}

// A product installation (netfix/product.h, outside the lab profile) reads the player's netfix.ini
// over the switches the package ships (netfix/netfix.product.ini): a switch the player's file
// names keeps the player's value; one it does not name takes the shipped value. So a file written
// by an older package gains the switches added since (victim_contact in netfix 14, ui in 16) while
// every value the player wrote stays. Development and lab builds keep "missing = off".
inline FeatureMask withProductDefaults(const ParsedSwitches& player,
                                       const ParsedSwitches& shipped) {
    return (player.enabled & player.written) | (shipped.enabled & ~player.written);
}
} // namespace isaac::netfix
