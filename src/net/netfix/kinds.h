#pragma once
#include <array>
#include <cstdint>
#include <string_view>

// Allocation table for the netfix "kind" byte. Rules:
//   * Numbers are allocated here and only here, append only. A retired number is
//     never reused; leave its row commented out with the date it was retired.
//   * Each range belongs to one family. A new message takes the next free number
//     of its family's range and fixes its lane (reliable or unreliable) for life.
//   * Changing a registered message's payload layout bumps the version of the
//     capability (core/netfix/features.h) that sends it.
//   * 0x00 and 0xff are never valid.
namespace isaac::netfix::kinds {
enum class Lane : std::uint8_t { unreliable, reliable };
enum class Owner : std::uint8_t { channel, script };
struct Kind {
    std::uint8_t id;
    std::string_view name;
    Lane lane;
    Owner owner; // channel: produced and consumed in C++ only; script: Lua may send it.
};

// The channel's own control messages (C++ only).
inline constexpr std::uint8_t channelFirst = 0x01, channelLast = 0x1f;
// Feel capabilities (time alignment, entity ownership, damage reports).
inline constexpr std::uint8_t feelFirst = 0x20, feelLast = 0x7f;
// Platform capabilities (synchronised mod state, mod messages, service bridge).
inline constexpr std::uint8_t platformFirst = 0x80, platformLast = 0xdf;
// 0xe0-0xef reserved for a future family.
// Experiments and tests: either lane, Lua may send, never used by a shipped capability.
inline constexpr std::uint8_t experimentalFirst = 0xf0, experimentalLast = 0xfe;

inline constexpr std::uint8_t caps = 0x01;
// victim_hits v0: guest -> host, "my screen shows this projectile touching me" (payload in
// src/netfix/lua/victim_hits.lua, FORMAT).
inline constexpr std::uint8_t victimHitReport = 0x20;
// victim_hits v2: host -> guest, the verdict on one report (accepted, or rejected with the reason);
// v3 adds the outcome (damage taken, or accepted without damage).
inline constexpr std::uint8_t victimHitVerdict = 0x21;
// victim_hits v4: host -> guest, host identities of hostile projectiles that are out of scope
// (ProjectileFlags != 0): the guest neither reports, hides nor presents a hurt for them.
inline constexpr std::uint8_t victimHitScope = 0x22;
// victim_contact v1: guest -> host, "my screen shows this enemy's body touching me" (payload in
// src/netfix/lua/victim_contact.lua, same layout as victim_hit_report), and host -> guest, the
// verdict (same layout as victim_hit_verdict).
inline constexpr std::uint8_t victimContactReport = 0x23;
inline constexpr std::uint8_t victimContactVerdict = 0x24;
// victim_contact v1: host -> guest, enemies that stopped or started touching players (the view has
// no collision class): host identity and 1/0, at most 64 per message.
inline constexpr std::uint8_t victimContactTouch = 0x25;
// 0x26 and 0x27 are reserved for downstream extensions.
// dedicated_host v1: host -> guest, lobby auto-start countdown (active 1/0, whole seconds left;
// payload in src/netfix/lua/dedicated_host.lua, COUNTDOWN_FORMAT).
inline constexpr std::uint8_t dedicatedLobbyCountdown = 0x80;
// dedicated_host v2: host -> guest, the server's display name (1-48 bytes of UTF-8, no control
// characters; src/netfix/lua/dedicated_host.lua, NAME_KIND). v2 also gives 0x80's first byte a
// third value, 2 = "everyone is ready, starting now".
inline constexpr std::uint8_t dedicatedServerName = 0x81;
// world v2: host -> guest, the blueprint the host's floors are built from, or none (payload:
// src/netfix/lua/world.lua, encode; at most 3 + 64 * 12 bytes). Sent before a run starts and to
// each guest whose link comes up, so a guest builds the same floor itself.
inline constexpr std::uint8_t worldBlueprint = 0x83;

inline constexpr std::array<Kind, 10> registered{{
    {caps, "caps", Lane::reliable, Owner::channel},
    {victimHitReport, "victim_hit_report", Lane::reliable, Owner::script},
    {victimHitVerdict, "victim_hit_verdict", Lane::reliable, Owner::script},
    {victimHitScope, "victim_hit_scope", Lane::reliable, Owner::script},
    {victimContactReport, "victim_contact_report", Lane::reliable, Owner::script},
    {victimContactVerdict, "victim_contact_verdict", Lane::reliable, Owner::script},
    {victimContactTouch, "victim_contact_touch", Lane::reliable, Owner::script},
    {dedicatedLobbyCountdown, "dedicated_lobby_countdown", Lane::reliable, Owner::script},
    {dedicatedServerName, "dedicated_server_name", Lane::reliable, Owner::script},
    {worldBlueprint, "world_blueprint", Lane::reliable, Owner::script},
}};

constexpr bool experimental(std::uint8_t id) {
    return id >= experimentalFirst && id <= experimentalLast;
}
constexpr const Kind* find(std::uint8_t id) {
    for (const auto& kind : registered)
        if (kind.id == id)
            return &kind;
    return nullptr;
}
// Lua may send registered script kinds on their lane and experimental kinds on either lane.
constexpr bool scriptMaySend(std::uint8_t id, bool reliable) {
    if (experimental(id))
        return true;
    const auto* kind = find(id);
    return kind && kind->owner == Owner::script && (kind->lane == Lane::reliable) == reliable;
}
// Which lane an incoming kind may use; false for unknown kinds.
constexpr bool accepted(std::uint8_t id, bool reliable) {
    if (experimental(id))
        return true;
    const auto* kind = find(id);
    return kind && (kind->lane == Lane::reliable) == reliable;
}

constexpr bool validTable() {
    for (std::size_t i = 0; i < registered.size(); ++i) {
        const auto id = registered[i].id;
        if (id == 0 || id == 0xff || experimental(id) || (id > platformLast && id < 0xf0))
            return false;
        if ((registered[i].owner == Owner::channel) != (id >= channelFirst && id <= channelLast))
            return false;
        for (std::size_t j = i + 1; j < registered.size(); ++j)
            if (registered[j].id == id)
                return false;
    }
    return true;
}
static_assert(validTable(), "netfix kind table: duplicate, reserved or experimental number");
} // namespace isaac::netfix::kinds
