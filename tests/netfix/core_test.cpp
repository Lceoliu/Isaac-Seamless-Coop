// Portable netfix tests: framing, kind table, switches, capability negotiation,
// quotas and the link state machine. No sockets, no ENet, no game.
#include "core/netfix/dedicated_host.h"
#include "core/netfix/diag.h"
#include "core/netfix/code_patch.h"
#include "core/netfix/economy.h"
#include "compat/challenges/external.h"
#include "core/netfix/features.h"
#include "core/netfix/hud.h"
#include "core/netfix/lab_window.h"
#include "core/netfix/last_server.h"
#include "core/netfix/pause_row.h"
#include "core/netfix/roster.h"
#include "core/netfix/steam_ice.h"
#include "core/netfix/steam_invites.h"
#include "core/netfix/trace.h"
#include "core/netfix/ui.h"
#include "core/netfix/world.h"
#include "net/netfix/caps.h"
#include "net/netfix/channel.h"
#include "net/netfix/kinds.h"
#include "net/netfix/link.h"
#include "net/netfix/wire.h"
#include "test_support.h"
#include <array>
#include <cctype>
#include <cmath>
#include <cstring>
#include <map>
#include <filesystem>
#include <fstream>
#include <string>
#include <vector>

using namespace isaac::netfix;
namespace {
using namespace std::chrono_literals;
constexpr FeatureMask channelOn = bit(Feature::channel);

std::vector<std::uint8_t> bytes(std::string_view text) {
    return {text.begin(), text.end()};
}
void expect(bool value, const std::string& message) {
    if (!value)
        throw std::runtime_error(message);
}

struct Packet {
    std::uint8_t channel;
    std::vector<std::uint8_t> bytes;
    bool reliable;
};
struct Capture final : Sink {
    std::vector<Packet> packets;
    bool refuse = false;
    bool send(std::uint8_t channel, std::span<const std::uint8_t> data, bool reliable) override {
        if (refuse)
            return false;
        packets.push_back({channel, {data.begin(), data.end()}, reliable});
        return true;
    }
};

// A host link and a guest link joined by in-memory datagrams. Fences follow the
// upstream rule: the host raises its fence, the guest learns it from a fence datagram.
struct Pair {
    Link host, guest;
    std::uint32_t hostFence = 0, guestFence = 0;
    Clock::time_point now = Clock::time_point{} + 1h;
    Capture toGuest, toHost;
    bool compatible = true;
    void begin(FeatureMask hostSwitches, FeatureMask guestSwitches) {
        switches().set(hostSwitches);
        host.service(true, hostFence, false, now, toGuest);
        switches().set(guestSwitches);
        guest.service(false, guestFence, false, now, toHost);
    }
    void deliver(Capture& from, Link& to, bool authority) {
        auto packets = std::move(from.packets);
        from.packets.clear();
        for (const auto& packet : packets)
            expect(to.receive(packet.bytes, packet.channel, compatible, authority,
                              authority ? hostFence : guestFence, now),
                   "a netfix datagram was left to upstream");
    }
    void pump(unsigned rounds = 3) {
        for (unsigned i = 0; i < rounds; ++i) {
            host.service(true, hostFence, false, now, toGuest);
            guest.service(false, guestFence, false, now, toHost);
            deliver(toGuest, guest, false);
            deliver(toHost, host, true);
        }
    }
    // Upstream's fence datagram: u8 envelope 2 | u32 fence, on reliable channel 0.
    void raiseFence() {
        ++hostFence;
        host.service(true, hostFence, false, now, toGuest);
    }
    void deliverFence() {
        const std::vector<std::uint8_t> fence{
            static_cast<std::uint8_t>(isaac::lan::datagram::Envelope::fence),
            static_cast<std::uint8_t>(hostFence >> 24), static_cast<std::uint8_t>(hostFence >> 16),
            static_cast<std::uint8_t>(hostFence >> 8), static_cast<std::uint8_t>(hostFence)};
        expect(!guest.receive(fence, isaac::lan::datagram::reliableChannel, true, false, guestFence,
                              now),
               "an upstream fence datagram was consumed");
        guestFence = hostFence;
    }
};

void wireFraming() {
    const auto payload = bytes("hello");
    const auto encoded = wire::encode(0x01020304, 0xf1, payload);
    expect(encoded.size() == wire::headerSize + payload.size(), "header size");
    expect(encoded[0] == wire::envelope && encoded[1] == 1 && encoded[4] == 4 &&
               encoded[5] == wire::version && encoded[6] == 0xf1,
           "header layout is u8 envelope | u32 big-endian fence | u8 version | u8 kind");
    const auto decoded = wire::decode(encoded, false);
    expect(decoded.error == wire::Error::none && decoded.fence == 0x01020304 &&
               decoded.kind == 0xf1 &&
               std::vector(decoded.payload.begin(), decoded.payload.end()) == payload,
           "round trip");
    expect(wire::decode(std::span(encoded).first(6), false).error == wire::Error::truncated,
           "truncated header accepted");
    auto envelope = encoded;
    envelope[0] = 0x41;
    expect(wire::decode(envelope, false).error == wire::Error::envelope, "foreign envelope");
    auto version = encoded;
    version[5] = wire::version + 1;
    expect(wire::decode(version, false).error == wire::Error::version, "other namespace version");
    const std::vector<std::uint8_t> limit(wire::maxUnreliablePayload, 7);
    expect(wire::decode(wire::encode(0, 0xf0, limit), false).error == wire::Error::none,
           "largest unreliable payload refused");
    const std::vector<std::uint8_t> over(wire::maxUnreliablePayload + 1, 7);
    expect(wire::decode(wire::encode(0, 0xf0, over), false).error == wire::Error::oversized,
           "oversized unreliable payload accepted");
    expect(wire::decode(wire::encode(0, 0xf0, over), true).error == wire::Error::none,
           "reliable limit applied to the wrong lane");
    const std::vector<std::uint8_t> reliableOver(wire::maxReliablePayload + 1, 7);
    expect(wire::decode(wire::encode(0, 0xf0, reliableOver), true).error == wire::Error::oversized,
           "oversized reliable payload accepted");
    expect(wire::ours(5) && wire::ours(6) && !wire::ours(0) && !wire::ours(4), "channel ownership");
}

void kindTable() {
    const auto* caps = kinds::find(kinds::caps);
    expect(caps && caps->name == "caps" && caps->lane == kinds::Lane::reliable &&
               caps->owner == kinds::Owner::channel,
           "caps registration");
    expect(!kinds::scriptMaySend(kinds::caps, true), "Lua may send channel control");
    expect(kinds::scriptMaySend(0xf0, true) && kinds::scriptMaySend(0xfe, false),
           "experimental kinds closed to Lua");
    expect(!kinds::scriptMaySend(0x20, false) && !kinds::scriptMaySend(0x85, true),
           "unregistered feel/platform kinds open to Lua");
    expect(kinds::scriptMaySend(kinds::worldBlueprint, true) &&
               !kinds::scriptMaySend(kinds::worldBlueprint, false) &&
               kinds::accepted(kinds::worldBlueprint, true) && kinds::worldBlueprint == 0x83,
           "world_blueprint: Lua, reliable lane only");
    expect(!kinds::scriptMaySend(0x00, true) && !kinds::scriptMaySend(0xff, true),
           "invalid kinds open");
    expect(kinds::accepted(kinds::caps, true) && !kinds::accepted(kinds::caps, false),
           "caps accepted on the unreliable lane");
    expect(!kinds::accepted(0x7f, true) && !kinds::accepted(0xe0, false), "unknown kind accepted");
    expect(kinds::scriptMaySend(kinds::victimHitVerdict, true) &&
               !kinds::scriptMaySend(kinds::victimHitVerdict, false) &&
               kinds::accepted(kinds::victimHitVerdict, true),
           "victim_hit_verdict: Lua, reliable lane only");
    expect(kinds::scriptMaySend(kinds::victimHitScope, true) &&
               !kinds::scriptMaySend(kinds::victimHitScope, false) &&
               kinds::accepted(kinds::victimHitScope, true),
           "victim_hit_scope: Lua, reliable lane only");
    expect(kinds::scriptMaySend(kinds::victimContactReport, true) &&
               kinds::scriptMaySend(kinds::victimContactVerdict, true) &&
               !kinds::scriptMaySend(kinds::victimContactReport, false) &&
               kinds::accepted(kinds::victimContactVerdict, true) &&
               kinds::scriptMaySend(kinds::victimContactTouch, true),
           "victim_contact kinds: Lua, reliable lane only");
    expect(kinds::scriptMaySend(kinds::dedicatedLobbyCountdown, true) &&
               !kinds::scriptMaySend(kinds::dedicatedLobbyCountdown, false) &&
               kinds::accepted(kinds::dedicatedLobbyCountdown, true),
           "dedicated_lobby_countdown: Lua, reliable lane only");
    expect(kinds::scriptMaySend(kinds::dedicatedServerName, true) &&
               !kinds::scriptMaySend(kinds::dedicatedServerName, false) &&
               kinds::accepted(kinds::dedicatedServerName, true) &&
               kinds::dedicatedServerName > kinds::platformFirst &&
               kinds::dedicatedServerName <= kinds::platformLast,
           "dedicated_server_name: Lua, reliable lane only, platform range");
    // A peer without this kind (an older build) drops it: unknown kinds are not accepted.
    expect(!kinds::accepted(0x85, true) && !kinds::accepted(0x85, false), "0x85 accepted");
    expect(kinds::validTable(), "kind table");
}

void switchParsing() {
    expect(parseSwitches("").enabled == 0, "empty file enabled something");
    auto on = parseSwitches("\xef\xbb\xbf; netfix\n[features]\n# comment\nchannel = true\r\n");
    expect(on.enabled == channelOn && on.warnings.empty(), "channel = true");
    expect(parseSwitches("[features]\nchannel = false\n").enabled == 0, "channel = false");
    auto invalid = parseSwitches("[features]\nchannel = yes\n");
    expect(invalid.enabled == 0 && invalid.warnings.size() == 1, "invalid value");
    auto unknown = parseSwitches("[features]\nfeel.time_align = true\n");
    expect(unknown.enabled == 0 && unknown.warnings.size() == 1, "unknown feature");
    auto section = parseSwitches("[other]\nchannel = true\n");
    expect(section.enabled == 0 && section.warnings.size() == 1, "key outside [features]");
    auto repeated = parseSwitches("[features]\nchannel = true\nchannel = false\n");
    expect(repeated.enabled == 0 && repeated.warnings.size() == 1, "repeated key");
    expect(parseSwitches("channel = true\n").enabled == 0, "key without a section");
    expect(parseSwitches("[features\nchannel = true\n").warnings.size() == 1, "bad header");
    switches().set(0);
    expect(!switches().enabled(Feature::channel), "default on");
    switches().set(channelOn);
    expect(switches().enabled(Feature::channel), "set");
    switches().set(0);
    expect(findFeature("channel") == Feature::channel && !findFeature("Channel"), "lookup");
}

// Switch steam_invites (core/netfix/steam_invites.h): what a held Steam join request carries and
// where it goes: our rooms are kept from the game, any other lobby reaches it, late or not.
void steamInvites() {
    namespace si = isaac::netfix::steam_invites;
    // The lobby a request names.
    std::array<std::uint8_t, si::presenceJoinSize> raw{};
    const std::uint64_t lobby = 109775242420967180ull, other = 109775242420967181ull;
    std::memcpy(raw.data(), &lobby, 8);
    expect(si::lobbyOf(si::lobbyInvite, raw.data(), si::lobbyInviteSize) == lobby, "333: lobby");
    expect(si::lobbyOf(si::lobbyInvite, raw.data(), 8) == 0, "333: short payload");
    raw.fill(0);
    const std::string connect = "+connect_lobby 109775242420967180";
    std::memcpy(raw.data() + 8, connect.data(), connect.size());
    expect(si::lobbyOf(si::presenceJoin, raw.data(), raw.size()) == lobby, "337: connect string");
    const std::string custom = "+join_party 42";
    raw.fill(0);
    std::memcpy(raw.data() + 8, custom.data(), custom.size());
    expect(si::lobbyOf(si::presenceJoin, raw.data(), raw.size()) == 0, "337: not a lobby");
    raw.fill('7'); // no terminator inside the 256 bytes
    expect(si::lobbyOf(si::presenceJoin, raw.data(), raw.size()) == 0, "337: unterminated");
    expect(si::lobbyOf(504, raw.data(), raw.size()) == 0, "other callbacks");
    expect(si::lobbyFromConnect("+connect_lobby 18446744073709551615") == UINT64_MAX &&
               si::lobbyFromConnect("+connect_lobby 18446744073709551616") == 0 &&
               si::lobbyFromConnect("+connect_lobby ") == 0 &&
               si::lobbyFromConnect("+connect_lobby 12a") == 0 &&
               si::lobbyFromConnect("+connect_lobby  12") == 0,
           "connect string bounds");
    // Judging by metadata: upstream's marker, any version, wins; data without it is someone else's.
    expect(si::judge("room-v1", 9) == si::Verdict::ours &&
               si::judge("room-v1", 0) == si::Verdict::ours,
           "marker = ours");
    expect(si::judge("", 3) == si::Verdict::foreign &&
               si::judge("room-v2", 3) == si::Verdict::foreign,
           "data without the marker = foreign");
    expect(si::judge("", 0) == si::Verdict::unknown, "no data yet = unknown");
    auto request = [](si::Source source, std::uint64_t id, std::int64_t since, void* target) {
        si::Request r;
        r.source = source;
        r.lobby = id;
        r.since = since;
        r.target = target;
        return r;
    };
    int gameA = 0, gameB = 0;
    // Ours: kept from the game as soon as the data says so.
    {
        si::Gate gate;
        expect(gate.hold(request(si::Source::invite, lobby, 0, &gameA)), "held");
        std::map<std::uint64_t, si::Verdict> data;
        int asked = 0;
        auto look = [&](si::Request& r) {
            if (!r.asked) {
                r.asked = true;
                ++asked;
            }
            return data.contains(r.lobby) ? data[r.lobby] : si::Verdict::unknown;
        };
        expect(gate.step(100, look).empty() && asked == 1, "unknown: still held, data asked once");
        expect(gate.step(200, look).empty() && asked == 1, "asked only once");
        data[lobby] = si::Verdict::ours;
        auto done = gate.step(300, look);
        expect(done.size() == 1 && done[0].outcome == si::Outcome::ours &&
                   !si::deliver(done[0].outcome) && gate.size() == 0,
               "ours: kept from the game");
    }
    // Foreign: the data arrived without the marker, or Steam answered and there is no data.
    {
        si::Gate gate;
        gate.hold(request(si::Source::presence, other, 0, &gameA));
        gate.hold(request(si::Source::invite, lobby, 0, &gameB));
        auto look = [&](si::Request& r) {
            r.asked = true;
            return r.lobby == other ? si::Verdict::foreign : si::Verdict::unknown;
        };
        auto done = gate.step(10, look);
        expect(done.size() == 1 && done[0].request.lobby == other &&
                   done[0].outcome == si::Outcome::foreign && si::deliver(done[0].outcome) &&
                   done[0].request.target == &gameA,
               "foreign: to the game, to the callback it came for");
        gate.answered(lobby); // LobbyDataUpdate_t: no data (a lobby that is gone, or empty)
        done = gate.step(20, look);
        expect(done.size() == 1 && done[0].outcome == si::Outcome::foreign && gate.size() == 0,
               "answered without the marker: to the game");
    }
    // The data request could not be made; nothing ever answered: both go to the game.
    {
        si::Gate gate;
        gate.hold(request(si::Source::invite, lobby, 0, &gameA));
        auto failed = gate.step(5, [](si::Request&) { return si::Verdict::failed; });
        expect(failed.size() == 1 && failed[0].outcome == si::Outcome::lookupFailed &&
                   si::deliver(failed[0].outcome),
               "lookup failed: to the game");
        gate.hold(request(si::Source::launch, lobby, 1000, nullptr));
        auto unknown = [](si::Request& r) {
            r.asked = true;
            return si::Verdict::unknown;
        };
        expect(gate.step(1000 + si::holdLimitMs - 1, unknown).empty(), "just under the limit");
        auto late = gate.step(1000 + si::holdLimitMs, unknown);
        expect(late.size() == 1 && late[0].outcome == si::Outcome::timeout &&
                   si::deliver(late[0].outcome) && late[0].request.source == si::Source::launch,
               "timeout: to the game");
        // An answer before the request was asked does not count (it is another lookup's).
        gate.hold(request(si::Source::invite, lobby, 0, &gameA));
        gate.answered(lobby);
        expect(gate.step(1, [](si::Request&) { return si::Verdict::unknown; }).empty(),
               "an answer to someone else's lookup");
    }
    // No lobby, or too many held: not held (the caller gives it to the game at once).
    {
        si::Gate gate;
        expect(!gate.hold(request(si::Source::invite, 0, 0, &gameA)), "no lobby: not held");
        for (std::size_t i = 0; i < si::maxHeld; ++i)
            expect(gate.hold(request(si::Source::invite, lobby + i, 0, &gameA)), "room to hold");
        expect(!gate.hold(request(si::Source::invite, other + 100, 0, &gameA)), "full: not held");
        // The game's callback went away: its requests end without delivery.
        auto gone = gate.forget(&gameA);
        expect(gone.size() == si::maxHeld && !si::deliver(gone[0].outcome) && gate.size() == 0,
               "forget: that callback's requests, not delivered");
        gate.hold(request(si::Source::invite, 1, 0, &gameB));
        expect(gate.forget(&gameA).empty() && gate.size() == 1, "forget: only that callback");
        expect(gate.forget(nullptr).empty(), "launch requests have no callback to forget");
    }
    // The command line without "+connect_lobby <lobby>", wherever it is and in any case.
    {
        auto equal = [](const char* a, std::string_view b) {
            if (std::strlen(a) != b.size())
                return false;
            for (std::size_t i = 0; i < b.size(); ++i)
                if (std::tolower(static_cast<unsigned char>(a[i])) !=
                    std::tolower(static_cast<unsigned char>(b[i])))
                    return false;
            return true;
        };
        std::vector<int> kept;
        const char* argv1[] = {"isaac-ng.exe", "-foo", "+Connect_Lobby", "109775242420967180",
                               "--bar"};
        expect(si::launchLobby(5, argv1, equal, kept) == lobby && kept == std::vector<int>{0, 1, 4},
               "launch lobby taken out");
        const char* argv2[] = {"isaac-ng.exe", "+connect_lobby"};
        expect(si::launchLobby(2, argv2, equal, kept) == 0 && kept.size() == 2,
               "no value: nothing taken out");
        const char* argv3[] = {"isaac-ng.exe", "+connect_lobby", "abc", "x"};
        expect(si::launchLobby(4, argv3, equal, kept) == 0 && kept.size() == 4,
               "not a lobby ID: nothing taken out");
        const char* argv4[] = {"+connect_lobby", "1"};
        expect(si::launchLobby(2, argv4, equal, kept) == 0 && kept.size() == 2,
               "the program name is never taken");
    }
    expect(std::string(si::name(si::Outcome::lookupFailed)) == "lookup_failed" &&
               std::string(si::name(si::Source::launch)) == "launch",
           "log names");
}

// A product installation fills the switches the player's netfix.ini does not name from the shipped
// file (features.h withProductDefaults); every value the player wrote stays.
void productDefaults() {
    const auto shipped = parseSwitches("[features]\nchannel = true\nvictim_hits = true\n"
                                       "victim_contact = true\nui = true\n");
    const auto all = bit(Feature::channel) | bit(Feature::victimHits) |
                     bit(Feature::victimContact) | bit(Feature::ui);
    expect(shipped.enabled == all && shipped.written == all, "shipped file");
    // netfix 14's file (no ui): ui comes from the package.
    const auto v14 =
        parseSwitches("[features]\nchannel = true\nvictim_hits = true\nvictim_contact = true\n");
    expect(withProductDefaults(v14, shipped) == all, "netfix 14 file gains ui");
    // netfix 10's file (no victim_contact, no ui): both come from the package.
    const auto v10 = parseSwitches("[features]\nchannel = true\nvictim_hits = true\n");
    expect(withProductDefaults(v10, shipped) == all, "netfix 10 file gains victim_contact and ui");
    // What the player wrote stays, true or false.
    const auto off = parseSwitches("[features]\nchannel = true\nvictim_hits = false\nui = false\n");
    expect(withProductDefaults(off, shipped) ==
               (bit(Feature::channel) | bit(Feature::victimContact)),
           "explicit false kept, missing victim_contact from the package");
    const auto everything = parseSwitches("[features]\nchannel = false\nvictim_hits = false\n"
                                          "victim_contact = false\nui = false\n");
    expect(withProductDefaults(everything, shipped) == 0, "all written off stays off");
    // An invalid value is written (and off), not a gap to fill.
    const auto invalid = parseSwitches("[features]\nui = maybe\n");
    expect(invalid.written == bit(Feature::ui) &&
               (withProductDefaults(invalid, shipped) & bit(Feature::ui)) == 0,
           "invalid value counts as written");
    // A switch the package does not ship stays off unless written (dedicated_host, diagnostics).
    const auto empty = parseSwitches("");
    expect(withProductDefaults(empty, shipped) == all, "empty file: the package's switches");
    expect((withProductDefaults(empty, shipped) &
            (bit(Feature::dedicatedHost) | bit(Feature::diagnostics))) == 0,
           "unshipped switches stay off");
    const auto server = parseSwitches("[features]\ndedicated_host = true\n");
    expect(withProductDefaults(server, shipped) == (all | bit(Feature::dedicatedHost)),
           "written dedicated_host kept");
    // Not in a section: not written.
    expect(parseSwitches("ui = false\n").written == 0, "key without a section is not written");
}

// The minimap marks' colours (core/netfix/ui.h): eight, the first four upstream's ImGui dots, and
// never out of the table (upstream's table had four entries for up to eight player numbers).
void markColors() {
    namespace u = ::isaac::netfix::ui;
    // IM_COL32(r, g, b, 255) = 0xff << 24 | b << 16 | g << 8 | r
    constexpr std::uint32_t upstream[] = {0xff4b4bf0u, 0xffffa656u, 0xff42dbf9u, 0xff70e25eu};
    for (unsigned i = 0; i < 4; ++i)
        expect(u::dotColor(i, 1.0f) == upstream[i], "upstream colour " + std::to_string(i));
    for (unsigned i = 0; i < 10; ++i)
        for (unsigned j = i + 1; j < 10; ++j)
            expect((u::dotColor(i, 1) & 0xffffffu) != (u::dotColor(j, 1) & 0xffffffu),
                   "distinct colours");
    for (unsigned i = 10; i < 32; ++i)
        expect(u::dotColor(i, 1) == u::dotColor(i % 10, 1), "wraps");
    expect((u::dotColor(0, 0.5f) >> 24) == 127 && (u::dotColor(0, 2) >> 24) == 255 &&
               (u::dotColor(0, -1) >> 24) == 0,
           "alpha");
    expect(!u::ownsMinimapMarks(), "no source: upstream's dots");
    u::marksSource = [] { return true; };
    expect(u::ownsMinimapMarks(), "source");
    u::marksSource = nullptr;
}

constexpr std::array<FeatureInfo, 3> testCatalog{
    {{"channel", 1}, {"feel.test", 2}, {"platform.test", 1}}};

void capsCodec() {
    const auto encoded = caps::encode(caps::Role::guest, 0b101, testCatalog);
    const auto list = caps::decode(encoded, testCatalog);
    expect(list && list->role == caps::Role::guest && list->mask == 0b101 && list->unknown == 0,
           "round trip");
    constexpr std::array<FeatureInfo, 3> otherVersions{
        {{"channel", 1}, {"feel.test", 3}, {"platform.test", 1}}};
    const auto mismatch =
        caps::decode(caps::encode(caps::Role::host, 0b111, otherVersions), testCatalog);
    expect(mismatch && mismatch->mask == 0b101 && mismatch->unknown == 1,
           "another version counted as the same capability");
    expect(caps::decode(caps::encode(caps::Role::host, 1), features)->mask == 1,
           "built-in catalog");
    auto broken = encoded;
    broken[0] = 2;
    expect(!caps::decode(broken, testCatalog), "unknown role");
    expect(!caps::decode(std::span(encoded).first(encoded.size() - 1), testCatalog), "truncated");
    auto trailing = encoded;
    trailing.push_back(0);
    expect(!caps::decode(trailing, testCatalog), "trailing bytes");
    const std::vector<std::uint8_t> upper{0, 1, 2, 'A', 'b', 0, 1};
    expect(!caps::decode(upper, testCatalog), "name characters");
    const std::vector<std::uint8_t> empty{0, 1, 0, 0, 1};
    expect(!caps::decode(empty, testCatalog), "empty name");
    const std::vector<std::uint8_t> crowded{0, caps::maxEntries + 1};
    expect(!caps::decode(crowded, testCatalog), "too many entries");
}

void capsNegotiation() {
    const auto start = Clock::time_point{} + 1h;
    caps::Negotiation guest, host;
    guest.start(caps::Role::guest, 0b11);
    host.start(caps::Role::host, 0b01);
    unsigned sent = 0;
    for (auto now = start; now < start + 20s; now += 100ms)
        sent += guest.poll(now, testCatalog).has_value();
    expect(sent == caps::maxAttempts, "unanswered guest retried without bound");
    guest.fenceChanged();
    expect(guest.poll(start + 21s, testCatalog).has_value(), "fence change did not re-arm");
    const auto offer =
        caps::decode(caps::encode(caps::Role::guest, 0b11, testCatalog), testCatalog);
    expect(host.receive(*offer) && host.heard() == 0b11u, "host did not record the guest list");
    const auto answer = host.poll(start, testCatalog);
    expect(answer && !host.poll(start + 1s, testCatalog), "host must answer exactly once");
    expect(guest.receive(*caps::decode(*answer, testCatalog)) && guest.heard() == 0b01u,
           "guest did not record the host list");
    expect(!guest.poll(start + 60s, testCatalog), "answered guest kept sending");
    guest.fenceChanged();
    expect(!guest.poll(start + 61s, testCatalog), "fence change re-opened a settled guest");
    expect(!host.receive(*caps::decode(*answer, testCatalog)), "host accepted a host list");
}

void quotas() {
    const auto start = Clock::time_point{} + 1h;
    RateLimit limit({10, 3, 1000, 100});
    unsigned admitted = 0;
    for (unsigned i = 0; i < 10; ++i)
        admitted += limit.admit(start, 1);
    expect(admitted == 3, "burst");
    expect(limit.admit(start + 100ms, 1) && !limit.admit(start + 100ms, 1), "refill rate");
    RateLimit bytesLimit({1000, 100, 1000, 100});
    expect(bytesLimit.admit(start, 100) && !bytesLimit.admit(start, 1), "byte burst");
    expect(bytesLimit.admit(start + 50ms, 50) && !bytesLimit.admit(start + 50ms, 10),
           "byte refill");
}

void linkLanes() {
    Pair pair;
    pair.begin(channelOn, channelOn);
    expect(!pair.host.active() && !pair.guest.active(), "active before negotiation");
    pair.pump();
    expect(pair.host.active() && pair.guest.active(), "negotiation did not complete");
    for (unsigned i = 1; i <= 3; ++i)
        expect(pair.guest.send(0xf0, bytes("move" + std::to_string(i)), false, pair.now) ==
                   SendResult::queued,
               "unreliable send");
    expect(pair.guest.send(0xf1, bytes("other"), false, pair.now) == SendResult::queued, "kind 2");
    for (unsigned i = 1; i <= 3; ++i)
        expect(pair.guest.send(0xf2, bytes("event" + std::to_string(i)), true, pair.now) ==
                   SendResult::queued,
               "reliable send");
    pair.pump(1);
    std::vector<std::string> taken;
    while (auto frame = pair.host.take())
        taken.push_back(std::to_string(frame->kind) + ":" +
                        std::string(frame->payload.begin(), frame->payload.end()) +
                        (frame->reliable ? ":r" : ":u"));
    const std::vector<std::string> expected{"242:event1:r", "242:event2:r", "242:event3:r",
                                            "240:move3:u", "241:other:u"};
    expect(taken == expected, "delivery order or latest-only semantics");
    const auto out = pair.guest.counters();
    expect(out.supersededOut == 2 && out.sentUnreliable == 2 && out.sentReliable == 4,
           "sender counters (3 reliable + the guest's caps)");
    // Unreliable frames that arrive faster than the main thread takes them.
    for (unsigned i = 0; i < 3; ++i) {
        pair.guest.send(0xf0, bytes(std::to_string(i)), false, pair.now);
        pair.pump(1);
    }
    const auto latest = pair.host.take();
    expect(latest && latest->payload == bytes("2") && !pair.host.take(), "newest frame lost");
    const auto in = pair.host.counters();
    expect(in.supersededIn == 2 && in.receivedUnreliable == 5, "receiver counters");
}

void linkLimits() {
    Pair pair;
    pair.begin(channelOn, channelOn);
    expect(pair.guest.send(0xf0, bytes("x"), true, pair.now) == SendResult::inactive,
           "sent before negotiation");
    pair.pump();
    auto& guest = pair.guest;
    expect(guest.send(kinds::caps, bytes("x"), true, pair.now) == SendResult::badKind,
           "Lua sent channel control");
    expect(guest.send(0x20, bytes("x"), false, pair.now) == SendResult::badKind,
           "unregistered kind");
    const std::vector<std::uint8_t> big(wire::maxUnreliablePayload + 1);
    expect(guest.send(0xf0, big, false, pair.now) == SendResult::tooLarge, "oversized");
    // Burst of 32 messages (the reliable quota), refilled at 64 per second; the
    // outgoing queue holds 32 until the network thread drains it.
    const auto burst = [&](unsigned count) {
        std::array<unsigned, 3> results{};
        for (unsigned i = 0; i < count; ++i) {
            const auto result = guest.send(0xf0, bytes("r"), true, pair.now);
            results[0] += result == SendResult::queued;
            results[1] += result == SendResult::queueFull;
            results[2] += result == SendResult::rateLimited;
        }
        return results;
    };
    expect(burst(100) == std::array<unsigned, 3>{32, 0, 68}, "reliable rate quota");
    pair.now += 1s;
    expect(burst(40) == std::array<unsigned, 3>{0, 32, 8}, "reliable queue bound");
    const auto counters = guest.counters();
    expect(counters.rejectedInactive == 1 && counters.rejectedKind == 2 &&
               counters.rejectedSize == 1 && counters.rejectedQueue == 32 &&
               counters.rejectedRate == 76,
           "rejection counters");
    // Hostile or broken input on our channels never reaches upstream and never throws.
    auto& host = pair.host;
    const auto receive = [&](const std::vector<std::uint8_t>& packet, std::uint8_t channel) {
        expect(host.receive(packet, channel, true, true, pair.hostFence, pair.now),
               "netfix datagram left to upstream");
    };
    receive({1, 2, 3}, wire::reliableChannel);
    auto version = wire::encode(0, 0xf0, bytes("v"));
    version[5] = 9;
    receive(version, wire::reliableChannel);
    receive(wire::encode(0, 0x7f, bytes("k")), wire::reliableChannel);
    receive(wire::encode(0, kinds::caps, bytes("c")), wire::unreliableChannel);
    const std::vector<std::uint8_t> badRole{9, 9};
    receive(wire::encode(0, kinds::caps, badRole), wire::reliableChannel);
    const auto in = host.counters();
    expect(in.droppedMalformed == 2 && in.droppedVersion == 1 && in.droppedKind == 1 &&
               in.droppedChannel == 1,
           "inbound drop counters");
    // Inbound quota: twice the sender's burst (64), then a bounded queue of 64.
    pair.now += 10s;
    const auto flood = wire::encode(0, 0xf3, bytes("flood"));
    for (unsigned i = 0; i < 74; ++i)
        receive(flood, wire::reliableChannel);
    pair.now += 10s;
    for (unsigned i = 0; i < 5; ++i)
        receive(flood, wire::reliableChannel);
    const auto limits = host.counters();
    expect(limits.droppedRate == 10 && limits.droppedQueue == 5 &&
               limits.receivedReliable == 1 + Link::incomingReliable,
           "inbound quota and queue bound");
    // ENet refusing a packet is counted, not thrown.
    pair.now += 10s;
    pair.toGuest.refuse = true;
    host.send(0xf0, bytes("lost"), false, pair.now);
    host.service(true, pair.hostFence, false, pair.now, pair.toGuest);
    expect(host.counters().sendFailed == 1, "send failure not counted");
}

void linkFence() {
    Pair pair;
    pair.begin(channelOn, channelOn);
    pair.pump();
    // Unreliable frames waiting on either side are stale after a floor change.
    pair.guest.send(0xf0, bytes("old"), false, pair.now);
    pair.pump(1);
    pair.host.send(0xf0, bytes("queued"), false, pair.now);
    pair.raiseFence();
    expect(!pair.host.take(), "stale unreliable frame survived the host fence change");
    expect(pair.toGuest.packets.empty(), "stale outgoing unreliable frame was sent");
    // A reliable frame of the new generation overtakes the fence datagram.
    pair.host.send(0xf2, bytes("new floor"), true, pair.now);
    pair.host.service(true, pair.hostFence, false, pair.now, pair.toGuest);
    pair.deliver(pair.toGuest, pair.guest, false);
    expect(!pair.guest.take() && pair.guest.counters().heldFence == 1, "early frame not held");
    pair.guest.send(0xf0, bytes("guest old"), false, pair.now);
    pair.guest.service(false, pair.guestFence, false, pair.now, pair.toHost);
    pair.deliver(pair.toHost, pair.host, true);
    expect(!pair.host.take() && pair.host.counters().droppedFence == 1,
           "guest frame from the previous generation accepted");
    pair.deliverFence();
    const auto released = pair.guest.take();
    expect(released && released->payload == bytes("new floor"), "held frame not released");
    // A frame for a generation that the guest never reaches is dropped.
    pair.host.send(0xf2, bytes("skipped"), true, pair.now);
    pair.host.service(true, pair.hostFence, false, pair.now, pair.toGuest);
    auto skipped = std::move(pair.toGuest.packets);
    pair.toGuest.packets.clear();
    for (auto& packet : skipped) {
        packet.bytes[4] += 1; // pretend it was sent under fence + 1
        pair.guest.receive(packet.bytes, packet.channel, true, false, pair.guestFence, pair.now);
    }
    pair.raiseFence();
    pair.raiseFence();
    pair.deliverFence();
    pair.guest.service(false, pair.guestFence, false, pair.now, pair.toHost);
    expect(!pair.guest.take() && pair.guest.counters().droppedFence == 1,
           "frame of a skipped generation delivered");
    // Messages keep flowing in the new generation; negotiation is not repeated.
    const auto before = pair.guest.counters().sentReliable;
    pair.guest.send(0xf0, bytes("fresh"), false, pair.now);
    pair.pump(1);
    const auto fresh = pair.host.take();
    expect(fresh && fresh->payload == bytes("fresh") && fresh->fence == pair.hostFence,
           "traffic after the fence");
    expect(pair.guest.counters().sentReliable == before && pair.guest.active(),
           "fence change re-negotiated");
}

void linkPassthrough() {
    // Every switch off: nothing is sent, upstream keeps all of its datagrams.
    Pair pair;
    pair.begin(0, 0);
    for (unsigned i = 0; i < 10; ++i) {
        pair.now += 1s;
        pair.pump();
    }
    expect(pair.toGuest.packets.empty() && pair.toHost.packets.empty(), "bytes sent while off");
    expect(pair.guest.send(0xf0, bytes("x"), false, pair.now) == SendResult::inactive,
           "send accepted while off");
    const std::vector<std::uint8_t> upstream{0, 0, 0, 0, 0, 1};
    for (std::uint8_t channel = 0; channel < wire::upstreamChannels; ++channel)
        expect(!pair.host.receive(upstream, channel, true, true, 0, pair.now),
               "upstream datagram consumed while off");
    expect(pair.guest.receive(wire::encode(0, kinds::caps, caps::encode(caps::Role::host, 1)),
                              wire::reliableChannel, true, false, 0, pair.now) &&
               pair.guest.counters().droppedDisabled == 1 && !pair.guest.peerFeatures(),
           "netfix datagram while off");
    // Before the preflight completes our datagrams are dropped, never passed on.
    Link early;
    switches().set(channelOn);
    expect(early.receive(wire::encode(0, 0xf0, bytes("x")), wire::unreliableChannel, false, true, 0,
                         pair.now) &&
               early.counters().droppedEarly == 1,
           "datagram before the preflight");
    switches().set(0);
}

FeatureMask negotiated(bool hostOn, bool guestOn, bool& hostActive, bool& guestActive,
                       std::size_t& bytesSent) {
    Pair pair;
    pair.begin(hostOn ? channelOn : 0, guestOn ? channelOn : 0);
    // Six seconds in 100 ms steps: long enough for every retry of an unanswered guest.
    for (unsigned i = 0; i <= 60; ++i) {
        bytesSent += pair.toGuest.packets.size() + pair.toHost.packets.size();
        pair.deliver(pair.toGuest, pair.guest, false);
        pair.deliver(pair.toHost, pair.host, true);
        pair.now += 100ms;
        pair.host.service(true, 0, false, pair.now, pair.toGuest);
        pair.guest.service(false, 0, false, pair.now, pair.toHost);
    }
    hostActive = pair.host.active();
    guestActive = pair.guest.active();
    return pair.guest.peerFeatures().value_or(0);
}

void linkCaps() {
    struct Case {
        bool hostOn, guestOn, active;
        std::size_t datagrams;
    };
    for (const auto& c :
         {Case{true, true, true, 2}, Case{true, false, false, 0},
          Case{false, true, false, caps::maxAttempts}, Case{false, false, false, 0}}) {
        bool hostActive = false, guestActive = false;
        std::size_t sent = 0;
        const auto hostList = negotiated(c.hostOn, c.guestOn, hostActive, guestActive, sent);
        expect(hostActive == c.active && guestActive == c.active,
               "channel effective with host " + std::to_string(c.hostOn) + " guest " +
                   std::to_string(c.guestOn));
        expect(sent == c.datagrams, "negotiation datagrams " + std::to_string(sent));
        expect(hostList == (c.active ? channelOn : 0), "announced list");
    }
    switches().set(0);
}

void channelFacade() {
    Pair pair;
    pair.begin(channelOn, channelOn);
    pair.pump();
    Route host{true, {}}, guest{false, {}};
    host.links[1] = &pair.host;
    guest.links[0] = &pair.guest;
    const auto payload = bytes("p");
    expect(send(guest, 1, 0xf0, payload, true, pair.now) == SendResult::badSlot &&
               send(host, 0, 0xf0, payload, true, pair.now) == SendResult::badSlot &&
               send(host, 10, 0xf0, payload, true, pair.now) == SendResult::badSlot,
           "a guest addressed another guest or the host addressed itself");
    expect(send(host, 2, 0xf0, payload, true, pair.now) == SendResult::inactive, "empty seat");
    expect(send(guest, 0, 0xf0, payload, true, pair.now) == SendResult::queued, "guest to host");
    pair.pump(1);
    Inbox inbox;
    const auto received = inbox.take(host);
    expect(received && received->slot == 1 && received->frame.payload == payload, "inbox");
    expect(!inbox.take(host), "inbox repeated a message");
    // Round robin across seats: one busy seat cannot starve another.
    Pair second;
    second.begin(channelOn, channelOn);
    second.pump();
    host.links[2] = &second.host;
    for (unsigned i = 0; i < 3; ++i) {
        pair.guest.send(0xf2, bytes("a"), true, pair.now);
        second.guest.send(0xf2, bytes("b"), true, second.now);
    }
    pair.pump(1);
    second.pump(1);
    std::string order;
    while (auto message = inbox.take(host))
        order += std::to_string(message->slot);
    expect(order == "212121", "inbox order " + order);
    switches().set(channelOn);
    expect(effective(host, Feature::channel) && effective(host, Feature::channel, 1) &&
               effective(guest, Feature::channel) && !effective(host, Feature::channel, 3),
           "effective");
    switches().set(0);
    expect(!effective(host, Feature::channel) && !effective(guest, Feature::channel),
           "effective with the local switch off");
}

// Lua may send experimental kinds only with [features] experimental_kinds = true.
void experimentalKinds() {
    constexpr FeatureMask experimentalOn = bit(Feature::experimentalKinds);
    const auto parsed = parseSwitches("[features]\nchannel = true\nexperimental_kinds = true\n");
    expect(parsed.enabled == (channelOn | experimentalOn) && parsed.warnings.empty(),
           "experimental_kinds = true");
    expect(findFeature("experimental_kinds") == Feature::experimentalKinds, "lookup");
    Pair pair;
    pair.begin(channelOn, channelOn);
    pair.pump();
    Route host{true, {}}, guest{false, {}};
    host.links[1] = &pair.host;
    guest.links[0] = &pair.guest;
    const auto payload = bytes("e");
    switches().set(channelOn);
    expect(scriptSend(guest, 0, 0xf0, payload, false, pair.now) == SendResult::experimentalOff &&
               scriptSend(host, 1, 0xfe, payload, true, pair.now) == SendResult::experimentalOff,
           "experimental kind sent with the switch off");
    expect(scriptSend(host, 0, 0xf0, payload, true, pair.now) == SendResult::badSlot,
           "slot check skipped for a refused experimental kind");
    expect(scriptSend(host, 2, 0xf0, payload, true, pair.now) == SendResult::experimentalOff,
           "refusal on an empty seat");
    expect(scriptSend(guest, 0, kinds::caps, payload, true, pair.now) == SendResult::badKind,
           "non-experimental kinds follow the normal rules");
    expect(name(SendResult::experimentalOff) == "experimental_off", "reason name");
    expect(pair.guest.counters().rejectedExperimental == 1 &&
               pair.host.counters().rejectedExperimental == 1 &&
               pair.guest.counters().rejectedKind == 1,
           "refusal counters");
    pair.pump(1);
    expect(!pair.host.take() && !pair.guest.take(), "a refused message was delivered");
    switches().set(channelOn | experimentalOn);
    expect(scriptSend(guest, 0, 0xf0, payload, false, pair.now) == SendResult::queued &&
               scriptSend(host, 1, 0xf1, payload, true, pair.now) == SendResult::queued,
           "experimental kind refused with the switch on");
    pair.pump(1);
    const auto up = pair.host.take();
    const auto down = pair.guest.take();
    expect(up && up->kind == 0xf0 && down && down->kind == 0xf1, "experimental kinds delivered");
    expect(pair.guest.counters().rejectedExperimental == 1, "counted while allowed");
    expect(effective(guest, Feature::experimentalKinds) &&
               effective(host, Feature::experimentalKinds, 1) &&
               effective(host, Feature::experimentalKinds),
           "a local permission needs only the local switch");
    // A local permission never reaches the wire: the caps lists stay those of channel alone.
    expect(caps::encode(caps::Role::guest, announced(channelOn | experimentalOn)) ==
               caps::encode(caps::Role::guest, channelOn),
           "experimental_kinds announced");
    Pair both;
    both.begin(channelOn | experimentalOn, channelOn | experimentalOn);
    both.pump();
    expect(both.host.peerFeatures() == channelOn && both.guest.peerFeatures() == channelOn,
           "peer heard experimental_kinds");
    switches().set(0);
    expect(!effective(guest, Feature::experimentalKinds), "local permission with the switch off");
}
// With the diagnostics switch off no sink is installed: a seam evaluates nothing.
struct CollectSink final : diag::Sink {
    std::vector<diag::Record> records;
    void record(diag::Record value) override {
        records.push_back(value);
    }
};
void diagnosticsOff() {
    expect(!diag::active(), "a sink is installed by default");
    unsigned evaluated = 0;
    auto sequence = [&] {
        ++evaluated;
        return 7u;
    };
    NETFIX_DIAG(inputSent(sequence()));
    NETFIX_DIAG(viewApplied(sequence(), sequence()));
    expect(evaluated == 0, "a seam evaluated its arguments with the switch off");
    CollectSink collect;
    diag::sink().store(&collect);
    NETFIX_DIAG(inputSent(sequence()));
    std::array<std::uint32_t, 8> consumed{0, 11, 12};
    NETFIX_DIAG(inputConsumed(40, 3, consumed));
    diag::sink().store(nullptr);
    NETFIX_DIAG(inputSent(sequence()));
    expect(evaluated == 1 && collect.records.size() == 3, "records with a sink");
    expect(collect.records[1].slot == 1 && collect.records[1].a == 11 &&
               collect.records[1].b == 40 && collect.records[2].slot == 2,
           "consumed records per guest seat");
    // A local permission: never in the caps list.
    const auto parsed = parseSwitches("[features]\nchannel = true\ndiagnostics = true\n");
    expect(parsed.enabled == (channelOn | bit(Feature::diagnostics)) && parsed.warnings.empty(),
           "diagnostics = true");
    expect(announced(parsed.enabled) == channelOn, "diagnostics announced to the peer");
    // host_half_input is local too: only the host's own half-frame input changes.
    const auto half = parseSwitches("[features]\nchannel = true\nhost_half_input = true\n");
    expect(half.enabled == (channelOn | bit(Feature::hostHalfInput)) && half.warnings.empty(),
           "host_half_input = true");
    expect(announced(half.enabled) == channelOn, "host_half_input announced to the peer");
    expect(caps::encode(caps::Role::host, announced(half.enabled)) ==
               caps::encode(caps::Role::host, channelOn),
           "host_half_input changes the caps message");
    // ui is display only: local, never in the caps list.
    const auto ui = parseSwitches("[features]\nchannel = true\nui = true\n");
    expect(ui.enabled == (channelOn | bit(Feature::ui)) && ui.warnings.empty(), "ui = true");
    expect(announced(ui.enabled) == channelOn, "ui announced to the peer");
}

// The "Continue" row's record (switch ui, core/netfix/last_server.h).
void lastServer() {
    namespace last = last_server;
    const last::Record record{"127.0.0.1:31710", "以撒服务器"};
    expect(last::valid(record), "valid record");
    expect(last::format(record) == "address=127.0.0.1:31710\nname=以撒服务器\n", "format");
    expect(last::parse(last::format(record)) == record, "round trip");
    expect(last::parse("\xef\xbb\xbf"
                       "address=[::1]:29506\r\nname=\r\n") == last::Record{"[::1]:29506", ""},
           "BOM, CRLF, IPv6, no name");
    expect(last::parse("name=x\naddress=server.example-1.net:1\nother=1\n") ==
               last::Record{"server.example-1.net:1", "x"},
           "key order and unknown keys");
    expect(!last::parse(""), "empty file");
    expect(!last::parse("address=\nname=x\n"), "no address");
    expect(!last::parse("address=127.0.0.1\n"), "no port");
    expect(!last::parse("address=127.0.0.1:0\n") && !last::parse("address=127.0.0.1:65536\n"),
           "port range");
    expect(!last::parse("address=a b:1\n") && !last::parse("address=[zz]:1\n"), "bad host");
    expect(!last::parse("address=" + std::string(300, 'a') + ":1\n"), "long address");
    expect(!last::parse(std::string(2000, '\n') + "address=a:1\n"), "file too large");
    expect(last::parse("address=a:1\nname=bad\x01name\n") == last::Record{"a:1", ""},
           "a control character drops the name, not the record");
    expect(last::parse("address=a:1\nname=" + std::string(65, 'n') + "\n") ==
               last::Record{"a:1", ""},
           "a long name is dropped");
    expect(!last::valid({"a:1", "two\nlines"}), "a newline cannot reach the file");
    expect(!last::valid({"a:1:2:x", ""}) && last::valid({"a:65535", ""}), "address checks");
}

std::int64_t fakeNow = 0;
std::int64_t fakeClock() {
    return fakeNow;
}
std::vector<std::string> lines(const std::filesystem::path& path) {
    std::ifstream file(path, std::ios::binary);
    std::vector<std::string> result;
    for (std::string line; std::getline(file, line);)
        result.push_back(line);
    return result;
}
bool has(const std::string& line, const std::string& part) {
    return line.find(part) != std::string::npos;
}
void traceWriter() {
    const auto path = std::filesystem::temp_directory_path() / "netfix-trace-writer-test.jsonl";
    diag::TraceWriter::Options options;
    options.path = path;
    options.build = "0.13.1+netfix.test";
    options.switches = "diagnostics:on";
    options.clockName = "fake";
    options.pid = 42;
    options.frequency = 1000;
    options.clock = fakeClock;
    options.interval = 5ms;
    {
        diag::TraceWriter writer(options);
        fakeNow = 100;
        writer.record({diag::Event::framePresented}); // before the role is known: held back
        fakeNow = 110;
        writer.record({diag::Event::inputSampled, {}, 1, 5});
        writer.record({diag::Event::inputSent, {}, 0, 5});
        fakeNow = 150;
        writer.record({diag::Event::viewApplied, {}, 0, 900, 5});
        writer.record({diag::Event::framePresented});
        diag::Record shot{diag::Event::mark, diag::Mark::screenShot};
        shot.v = {123456789, 10.5, -3, 13};
        writer.record(shot);
        for (std::int64_t t : {200, 700, 1250}) {
            fakeNow = t;
            writer.record({diag::Event::playerUpdate, {}, 0, 1});
        }
        expect(std::string(writer.role()) == "client", "role from a guest event");
        writer.close();
        const auto totals = writer.totals();
        expect(totals.written == 7 && totals.dropped == 0, "written events");
    }
    auto text = lines(path);
    expect(text.size() == 9, "line count " + std::to_string(text.size()));
    expect(has(text[0], "\"netfix_trace\":1") && has(text[0], "\"role\":\"client\"") &&
               has(text[0], "\"clock_frequency\":1000") && has(text[0], "\"pid\":42") &&
               has(text[0], "same machine only") && has(text[0], "diagnostics:on"),
           "header " + text[0]);
    expect(text[1] == "{\"e\":\"frame_presented\",\"t\":100,\"frame\":1,\"view\":0,\"seq\":0}",
           "held-back frame " + text[1]);
    expect(text[2] == "{\"e\":\"input_sampled\",\"t\":110,\"slot\":1,\"seq\":5}", text[2]);
    expect(text[4] == "{\"e\":\"view_applied\",\"t\":150,\"view\":900,\"ack\":5}", text[4]);
    expect(text[5] == "{\"e\":\"frame_presented\",\"t\":150,\"frame\":2,\"view\":900,\"seq\":5}",
           text[5]);
    expect(has(text[6], "\"e\":\"screen_shot\"") && has(text[6], "\"frame\":2") &&
               has(text[6], "\"view\":900") && has(text[6], "\"id\":123456789") &&
               has(text[6], "\"x\":10.5") && has(text[6], "\"size\":13"),
           text[6]);
    expect(text[7] ==
               "{\"e\":\"s0\",\"t\":1250,\"player_update\":3,\"player_update_intercepted\":3,"
               "\"half_update\":0,\"half_update_intercepted\":0}",
           text[7]);
    expect(text[8] == "{\"e\":\"end\",\"written\":7,\"dropped\":0}", text[8]);
    // Bounds: the queue and the file size cap drop and count instead of growing.
    options.maxQueued = 2;
    options.interval = std::chrono::milliseconds(10000);
    {
        diag::TraceWriter writer(options);
        for (unsigned i = 0; i < 5; ++i)
            writer.record({diag::Event::inputReceived, {}, 1, i});
        writer.close();
        expect(writer.totals().written == 2 && writer.totals().dropped == 3, "queue bound");
    }
    options.maxQueued = 100;
    options.maxBytes = 300;
    {
        diag::TraceWriter writer(options);
        for (unsigned i = 0; i < 20; ++i)
            writer.record({diag::Event::inputReceived, {}, 1, i});
        writer.close();
        const auto totals = writer.totals();
        expect(totals.written + totals.dropped == 20 && totals.dropped > 0 && totals.bytes <= 300,
               "file size bound");
        expect(has(lines(path).front(), "\"role\":\"host\""), "role from a host event");
    }
    // No role at all: the header is still written at close.
    {
        diag::TraceWriter writer(options);
        writer.record({diag::Event::framePresented});
        writer.close();
        expect(has(lines(path).front(), "\"role\":\"none\""), "header without a role");
    }
    // No session event within the role timeout: the header is written with role "none" while the
    // writer runs, and a later role line names the role once a session event arrives.
    options.maxBytes = std::uint64_t{1} << 20;
    options.interval = 5ms;
    options.roleTimeout = 20ms;
    {
        diag::TraceWriter writer(options);
        writer.record({diag::Event::framePresented});
        std::this_thread::sleep_for(200ms);
        auto early = lines(path);
        expect(early.size() == 2 && has(early[0], "\"role\":\"none\"") &&
                   has(early[1], "\"e\":\"frame_presented\""),
               "role timeout writes the header before close");
        writer.record({diag::Event::inputSampled, {}, 0, 1});
        std::this_thread::sleep_for(200ms);
        writer.close();
        auto text = lines(path);
        expect(text.size() == 5 && text[2] == "{\"e\":\"role\",\"role\":\"host\"}" &&
                   has(text[3], "\"e\":\"input_sampled\""),
               "role line after the timeout header");
    }
    // Process exit: flushAtExit writes the held events from the calling thread; close() then
    // only joins the (idle) writer thread.
    options.interval = std::chrono::milliseconds(10000);
    options.roleTimeout = std::chrono::milliseconds(10000);
    {
        diag::TraceWriter writer(options);
        std::this_thread::sleep_for(20ms); // the writer thread is waiting
        writer.record({diag::Event::framePresented});
        writer.record({diag::Event::inputReceived, {}, 1, 7});
        writer.flushAtExit();
        writer.flushAtExit();                         // a second call does nothing
        writer.record({diag::Event::framePresented}); // after the flush: not written
        auto text = lines(path);
        expect(text.size() == 4 && has(text[0], "\"role\":\"host\"") &&
                   has(text[1], "\"e\":\"frame_presented\"") &&
                   has(text[2], "\"e\":\"input_received\"") &&
                   text[3] == "{\"e\":\"end\",\"written\":2,\"dropped\":0,\"at_exit\":true}",
               "flush at exit");
        writer.close();
        expect(lines(path).size() == 4, "close after the exit flush adds nothing");
    }
    std::filesystem::remove(path);
}
// The mark catalogue: unique names, each mark found by name and by value, field names printed.
void markCatalog() {
    for (std::size_t i = 0; i < diag::marks.size(); ++i) {
        const auto& info = diag::marks[i];
        expect(static_cast<std::size_t>(info.mark) == i + 1, "marks are listed in enum order");
        expect(diag::findMark(info.name) == &info && diag::markInfo(info.mark) == &info,
               "lookup " + std::string(info.name));
        for (std::size_t j = i + 1; j < diag::marks.size(); ++j)
            expect(diag::marks[j].name != info.name, "repeated mark name");
    }
    expect(diag::findMark("nothing") == nullptr, "unknown mark name");
    diag::Record released{diag::Event::mark, diag::Mark::released};
    released.v = {7, 1, 320, 280.5, 300, 280};
    const auto line = diag::format(released);
    expect(line.find("\"e\":\"released\"") != std::string::npos &&
               line.find("\"reason\":1") != std::string::npos &&
               line.find("\"y\":280.5") != std::string::npos,
           line);
}
// The lab window policy never passes an activating ShowWindow command through.
void labShow() {
    using namespace isaac::netfix::lab;
    for (const int command :
         {swShowNormal, swShowMinimized, swShowMaximized, swShow, swRestore, swShowDefault})
        expect(nonActivatingShow(command) != command, "activating command kept");
    expect(nonActivatingShow(swShowNormal) == swShowNoActivate &&
               nonActivatingShow(swShow) == swShowNa &&
               nonActivatingShow(swShowMinimized) == swShowMinNoActive,
           "mapping");
    for (const int command : {0, 6, swShowNoActivate, swShowMinNoActive, swShowNa, 11})
        expect(nonActivatingShow(command) == command, "non-activating command changed");
}
// dedicated_host: where a returning guest goes, and who may go back to the lobby after a game over.
void dedicatedHost() {
    using namespace isaac::netfix;
    using dedicated::ReturnPlace;
    expect(dedicated::chooseReturn(false, true, true) == ReturnPlace::seat0,
           "switch off: upstream");
    expect(dedicated::chooseReturn(true, true, true) == ReturnPlace::own, "own room first");
    expect(dedicated::chooseReturn(true, false, true) == ReturnPlace::guest, "then a guest");
    expect(dedicated::chooseReturn(true, false, false) == ReturnPlace::seat0, "else seat 0");
    expect(announced(bit(Feature::dedicatedHost)) == bit(Feature::dedicatedHost),
           "dedicated_host must be announced");
    const auto both = bit(Feature::channel) | bit(Feature::dedicatedHost);
    expect(dedicated::hostAnnounced(both), "host announced");
    expect(!dedicated::hostAnnounced(bit(Feature::dedicatedHost)), "without the channel");
    expect(!dedicated::hostAnnounced(bit(Feature::channel)), "not announced");
    expect(!dedicated::hostAnnounced(std::nullopt), "nothing heard");
    const auto saved = switches().enabled();
    switches().set(0);
    expect(!dedicated::lobbyAfterGameOver(true, both), "host without its switch");
    expect(dedicated::lobbyAfterGameOver(false, both), "guest: the host's word is enough");
    switches().set(bit(Feature::dedicatedHost));
    expect(dedicated::lobbyAfterGameOver(true, std::nullopt), "host with its switch");
    expect(!dedicated::lobbyAfterGameOver(false, std::nullopt), "guest of an ordinary host");
    // native.netfix.announced: a stock guest (channel only) sees what its host announced.
    const auto channelOnly = bit(Feature::channel);
    Pair server;
    server.begin(both, channelOnly);
    server.pump();
    Route host{true, {}}, guest{false, {}};
    host.links[1] = &server.host;
    guest.links[0] = &server.guest;
    switches().set(channelOnly);
    expect(announced(guest, Feature::dedicatedHost), "guest: its host announced dedicated_host");
    expect(!effective(guest, Feature::dedicatedHost), "guest: not effective without its switch");
    expect(!announced(host, Feature::dedicatedHost), "host: no peer without a seat");
    expect(!announced(host, Feature::dedicatedHost, 1), "host: the guest did not announce it");
    expect(announced(host, Feature::channel, 1), "host: the guest announced the channel");
    Pair ordinary;
    ordinary.begin(channelOnly, channelOnly);
    ordinary.pump();
    guest.links[0] = &ordinary.guest;
    expect(!announced(guest, Feature::dedicatedHost), "guest of an ordinary host");
    switches().set(saved);
}
// Roster view (outer docs/DESIGN_UI.md 3.1): the three answers for a dedicated host (seat 0
// hidden), an ordinary host (nothing hidden = upstream) and with no live source (switch off /
// offline).
void rosterView() {
    namespace r = roster;
    constexpr unsigned dedicatedHost = 1u, ordinary = 0u;
    // Seat counts: one person (seats 0-1), four people + seat 0 (0-4), five to eight seats.
    for (unsigned seats = 2; seats <= isaac::party::maxPlayers; ++seats) {
        const unsigned all = (1u << seats) - 1u;
        // Ordinary host: upstream. Seat n is P(n + 1), everyone is everyone.
        for (int seat = 0; seat < static_cast<int>(seats); ++seat) {
            expect(r::shown(seat, ordinary) && !r::isHidden(seat, ordinary),
                   "ordinary: every seat shown");
            expect(r::number(seat, ordinary) == seat + 1, "ordinary: seat n is P(n+1)");
            expect(r::seatAt(seat, ordinary) == seat, "ordinary: position n is seat n");
            expect(r::colorIndex(static_cast<unsigned>(seat), ordinary) ==
                       static_cast<unsigned>(seat),
                   "ordinary: colour by seat");
        }
        expect(r::members(all, ordinary) == all, "ordinary: everyone");
        // Dedicated host: seat 0 hidden, seat n is P(n), the first person has P1's colour.
        expect(!r::shown(0, dedicatedHost) && r::isHidden(0, dedicatedHost),
               "dedicated: seat 0 hidden");
        expect(r::number(0, dedicatedHost) == 0, "dedicated: seat 0 has no number");
        for (int seat = 1; seat < static_cast<int>(seats); ++seat) {
            expect(r::shown(seat, dedicatedHost), "dedicated: guests shown");
            expect(r::number(seat, dedicatedHost) == seat, "dedicated: seat n is P(n)");
            expect(r::seatAt(seat - 1, dedicatedHost) == seat, "dedicated: P(n) is seat n");
            expect(r::colorIndex(static_cast<unsigned>(seat), dedicatedHost) ==
                       static_cast<unsigned>(seat - 1),
                   "dedicated: colour by player number");
        }
        expect(r::seatAt(static_cast<int>(isaac::party::maxPlayers) - 1, dedicatedHost) == -1,
               "dedicated: at most seven players");
        expect(r::members(all, dedicatedHost) == (all & ~1u), "dedicated: everyone = the guests");
        expect(std::popcount(r::members(all, dedicatedHost)) == static_cast<int>(seats) - 1,
               "dedicated: head count without seat 0");
    }
    // Invalid seats are neither shown nor hidden.
    expect(!r::shown(-1, ordinary) && !r::isHidden(-1, dedicatedHost) &&
               !r::isHidden(static_cast<int>(isaac::party::maxPlayers), dedicatedHost),
           "invalid seats");
    expect(r::seatAt(-1, ordinary) == -1, "negative position");
    expect(!r::colorIndex(std::optional<unsigned>{}, dedicatedHost), "no outline stays none");
    // Four people + seat 0: five connected seats, four shown, so the team HUD is not "local only".
    expect(std::popcount(r::members(0x1fu, dedicatedHost)) == 4, "4 people + server = 4 panels");
    // Live answers without a source (offline, switch off): nothing hidden.
    r::source = nullptr;
    expect(r::hidden() == 0 && r::members(0xffu) == 0xffu && !r::isHidden(0) &&
               r::colorOf(3) == 3 && !r::partyMissing(0x7u, 0x7u) && r::partyMissing(0x6u, 0x7u),
           "no source: upstream");
    // With a dedicated source: seat 0 missing from a room no longer asks for a gathering.
    r::source = [] { return 1u; };
    expect(r::hidden() == 1 && !r::partyMissing(0x6u, 0x7u) && r::partyMissing(0x2u, 0x7u) &&
               r::colorOf(1) == 0 && r::isHidden(0) && r::members(0x7u) == 0x6u,
           "dedicated source");
    r::source = nullptr;
    expect(r::hostHidden(true) == 1u && r::hostHidden(false) == 0u, "host answer");
}
void worldRules() {
    namespace nw = isaac::netfix::world;
    expect(nw::cells(0, 8) == std::vector<int>{0, 1, 13, 14}, "2x2 cells");
    expect(nw::cells(117, 6) == std::vector<int>{117, 118}, "2x1 cells");
    expect(nw::cells(12, 6).empty() && nw::cells(11 * 13 + 12, 8).empty() &&
               nw::cells(12 * 13, 4).empty() && nw::cells(0, 13).empty() &&
               nw::cells(-1, 1).empty(),
           "cells outside the grid");
    expect(nw::cells(0, 9) == std::vector<int>{1, 13, 14} && nw::safeIndex(0, 9) == 1 &&
               nw::safeIndex(5, 8) == 5,
           "L shape and safe index");
    // The W1 layout: 12 rooms 2x2 (bases rows 0-1 and 3-4, arenas rows 6-7), 8 rooms 2x1 (rows 9
    // and 11), columns 0, 3, 6, 9.
    std::vector<nw::Room> layout;
    for (const int row : {0, 3, 6})
        for (const int column : {0, 3, 6, 9})
            layout.push_back({row * 13 + column, 8, 1, 1, 1000 + column, 0});
    for (const int row : {9, 11})
        for (const int column : {0, 3, 6, 9})
            layout.push_back({row * 13 + column, 6, 1, 1, 2000 + column, 0});
    expect(layout.size() == 20 && nw::validate(layout, 1).empty(), "W1 layout accepted");
    expect(!nw::validate(layout, 0).empty() && !nw::validate(layout, 21).empty(), "start checked");
    auto touching = layout;
    touching[1].index = 2; // 2x2 at columns 2-3 touches the room at columns 0-1
    expect(nw::validate(touching, 1).find("share an edge") != std::string::npos, "shared edge");
    auto overlapping = layout;
    overlapping[1].index = 1;
    expect(nw::validate(overlapping, 1).find("overlaps") != std::string::npos, "overlap");
    auto diagonal = std::vector<nw::Room>{{0, 1, 1, 1, 0, 0}, {14, 1, 1, 1, 0, 0}};
    expect(nw::validate(diagonal, 2).empty(), "diagonal contact is fine");
    auto badKey = std::vector<nw::Room>{{0, 1, 1, 0, 0, 0}};
    expect(!nw::validate(badKey, 1).empty() && !nw::validate({}, 1).empty(), "type and count");
    expect(nw::roomSeed(0, 0) != 0 && nw::roomSeed(5, 1) != nw::roomSeed(5, 2), "room seeds");
    // Retain: the replica generated rooms of its own (list 0 at cells 84, 85; list 3 at 40) and
    // registered the authority's rooms (list 1 at cells 0, 1, 13, 14; list 2 at 117, 118); the
    // replica's own room at cell 99 still names list 1, which the authority uses elsewhere.
    std::array<int, nw::listSize> offsets{};
    offsets.fill(-1);
    for (const int cell : {84, 85})
        offsets[static_cast<std::size_t>(cell)] = 0;
    offsets[40] = 3;
    offsets[99] = 1;
    for (const int cell : {0, 1, 13, 14})
        offsets[static_cast<std::size_t>(cell)] = 1;
    for (const int cell : {117, 118})
        offsets[static_cast<std::size_t>(cell)] = 2;
    offsets[nw::cellCount + 7] = 0; // a mirror-world room of the replica's own
    const auto kept =
        nw::retain(offsets, {{0, 1, nw::cells(0, 8)}, {0, 2, nw::cells(117, 6)}, {4, 1, {0}}});
    expect(kept.cleared == std::vector<int>{40, 84, 85, 99, nw::cellCount + 7} &&
               kept.roomCount == 3,
           "retain drops the replica's own rooms");
    expect(nw::retain(offsets, {}).roomCount == 0, "nothing kept, nothing known");
}
void pauseRow() {
    namespace pr = pause_row;
    namespace a = ::isaac::input::action;
    pr::State s;
    auto step = pr::triggered(s, 1, a::menuDown);
    expect(!step.swallow && !s.extra, "options -> down is the engine's");
    step = pr::triggered(s, pr::myStuffSelection, a::menuDown);
    expect(step.swallow && step.selection < 0 && s.extra, "my stuff -> down selects the row");
    step = pr::triggered(s, pr::myStuffSelection, a::menuDown);
    expect(step.swallow && step.selection == pr::exitSelection && !s.extra,
           "row -> down selects exit");
    step = pr::triggered(s, pr::exitSelection, a::menuUp);
    expect(step.swallow && step.selection == pr::myStuffSelection && s.extra,
           "exit -> up selects the row (native on my stuff)");
    step = pr::triggered(s, pr::myStuffSelection, a::menuUp);
    expect(step.swallow && step.selection == pr::myStuffSelection && !s.extra,
           "row -> up selects my stuff");
    expect(!pr::triggered(s, pr::exitSelection, a::menuDown).swallow,
           "exit -> down wraps natively");
    expect(!pr::triggered(s, 0, a::menuUp).swallow, "resume -> up wraps natively");
    pr::triggered(s, pr::myStuffSelection, a::menuDown);
    expect(!pr::triggered(s, pr::myStuffSelection, a::menuBack).swallow && s.extra,
           "back on the row keeps its native meaning");
    expect(!pr::triggered(s, pr::myStuffSelection, a::menuPause).swallow,
           "pause on the row keeps its native meaning");
    step = pr::triggered(s, pr::myStuffSelection, a::menuConfirm);
    expect(step.swallow && s.panel, "confirm on the row opens the page");
    expect(pr::held(s, true) && !pr::held(s, false), "the page swallows held inputs");
    for (const int action : {a::menuRight, a::menuDown, a::menuBack, a::menuConfirm})
        expect(pr::triggered(s, pr::myStuffSelection, action).swallow,
               "the page takes action " + std::to_string(action));
    const auto bits = pr::drain(s);
    expect(bits == (pr::actionBit(a::menuRight) | pr::actionBit(a::menuDown) |
                    pr::actionBit(a::menuBack) | pr::actionBit(a::menuConfirm)),
           "the page's actions are recorded");
    expect(pr::drain(s) == 0, "drain clears");
    expect(pr::actionBit(40) == 0 && pr::actionBit(-1) == 0, "no bit past 31");
    pr::reset(s);
    expect(!s.extra && !s.panel && !pr::held(s, true), "reset leaves nothing selected");
    // U4: the row's page says so; MY STUFF opens the mode's Stuff page only when the mode asks.
    pr::triggered(s, pr::myStuffSelection, a::menuDown);
    pr::triggered(s, pr::myStuffSelection, a::menuConfirm);
    expect(s.panel && s.page == pr::rowPage, "the row opens the row's page");
    pr::close(s);
    expect(!s.panel && s.page == 0 && s.extra, "close keeps the row selected");
    pr::reset(s);
    expect(!pr::triggered(s, pr::myStuffSelection, a::menuConfirm).swallow && !s.panel,
           "my stuff is the engine's unless the mode asks");
    s.stuff = true;
    step = pr::triggered(s, pr::myStuffSelection, a::menuConfirm);
    expect(step.swallow && s.panel && s.page == pr::stuffPage && !s.extra,
           "my stuff opens the mode's Stuff page");
    expect(pr::triggered(s, pr::myStuffSelection, a::menuLeft).swallow &&
               pr::drain(s) == pr::actionBit(a::menuLeft),
           "the Stuff page takes the input");
    pr::close(s);
    expect(!pr::triggered(s, 1, a::menuConfirm).swallow, "confirm on options stays the engine's");
}

// The engine HUD settings' portable decisions (src/core/netfix/hud.h): a column is emptied once per
// change of its flag, and only when there is a HUD to apply it to.
void hudRules() {
    namespace h = hud;
    h::Toggle t;
    expect(!t.step(false), "no change while the flag stays off");
    auto change = t.step(true);
    expect(change && *change, "turning on is one change");
    expect(t.step(true).has_value(), "not applied (no HUD yet): still a change on the next call");
    t.applied(true);
    expect(!t.step(true), "applied: no reset on the following frames");
    change = t.step(false);
    expect(change && !*change, "turning off is one change");
    t.applied(false);
    expect(!t.step(false), "back to the engine's own state");
    expect(!h::statsHidden().load() && !h::itemsHidden().load(), "both columns start shown");

    expect(h::bossLift(-24.0) == -24.0f, "a lift inside the range is kept");
    expect(h::bossLift(-200.0) == h::bossLiftMin, "a lift past the top is clamped");
    expect(h::bossLift(15.0) == 0.0f, "the bar is never pushed below the engine's place");
    expect(h::bossLift(std::nan("")) == 0.0f, "NaN leaves the bar to the engine");
    expect(h::bossLift(-1e300) == h::bossLiftMin, "a huge lift is clamped");
}

// A checked code byte (src/core/netfix/code_patch.h): written only into a window that reads as
// the site says, and only between the engine's value and the mode's.
// U5 2b: the settings' expiry (core/netfix/hud.h Lease): staleFrames frames without a call give
// everything back once; a call every frame never does.
void hudLease() {
    hud::Lease lease;
    expect(!lease.tick() && !lease.active(), "nothing set: nothing to give back");
    lease.renew();
    for (int frame = 0; frame < 200; ++frame) {
        lease.renew();
        expect(!lease.tick(), "renewed every frame: never stale");
    }
    int stale = 0, when = -1;
    for (int frame = 1; frame <= hud::staleFrames + 10; ++frame)
        if (lease.tick()) {
            ++stale;
            when = frame;
        }
    // The last renewed frame already ticked above; count only the frames without a renewal.
    expect(stale == 1 && when == hud::staleFrames,
           "stale once after staleFrames without a renewal");
    expect(!lease.active(), "given back: inactive until the next call");
}

void codePatch() {
    namespace c = code_patch;
    constexpr c::Site site{"test",
                           0x1000,
                           {0xc6, 0x85, 0x61, 0xff, 0xff, 0xff, 0x01, 0x8b, 0x86, 0x00, 0x00, 0x00,
                            0x00, 0x89, 0x85, 0x64},
                           0xe1ff, // bytes 9-12 not compared (a relocated address)
                           6,
                           0x00};
    static_assert(c::valid(site));
    auto engine = site.bytes;
    auto d = c::decide(site, engine, true);
    expect(d.step == c::Step::write && d.value == 0x00, "patching writes the mode's value");
    expect(c::decide(site, engine, false).step == c::Step::keep, "unpatched stays the engine's");
    auto patched = engine;
    patched[6] = 0x00;
    expect(c::decide(site, patched, true).step == c::Step::keep, "patched stays patched");
    d = c::decide(site, patched, false);
    expect(d.step == c::Step::write && d.value == 0x01, "restoring writes the engine's value");
    auto relocated = engine;
    relocated[10] = 0x5a;
    expect(c::decide(site, relocated, true).step == c::Step::write, "uncompared bytes may differ");
    auto other = engine;
    other[0] = 0x90;
    expect(c::decide(site, other, true).step == c::Step::refuse, "another build: refused");
    expect(c::decide(site, other, false).step == c::Step::refuse, "refused for restoring too");
    auto foreign = engine;
    foreign[6] = 0x02;
    expect(c::decide(site, foreign, true).step == c::Step::refuse,
           "a third value at the byte (someone else's patch): refused");
    auto unmasked = site;
    unmasked.mask = 0xffbf;
    expect(!c::valid(unmasked) && c::decide(unmasked, engine, true).step == c::Step::refuse,
           "a site whose byte is not compared is refused");
    auto same = site;
    same.replacement = 0x01;
    expect(!c::valid(same), "a site that changes nothing is not valid");
    auto outside = site;
    outside.offset = c::window;
    expect(!c::valid(outside), "a byte outside the window is not valid");
}

void steamIce() {
    expect(findFeature("steam_ice") == Feature::steamIce, "steam_ice registered");
    expect((localOnly & bit(Feature::steamIce)) != 0, "steam_ice is local only");
    expect(announced(bit(Feature::steamIce)) == 0, "steam_ice stays off the wire");
    const auto parsed = parseSwitches("[features]\nsteam_ice = true\n");
    expect(parsed.warnings.empty() && parsed.enabled == bit(Feature::steamIce),
           "steam_ice parsed cleanly");
    const auto off = steam_ice::currentPolicy(0);
    expect(!off.enabled && off.iceEnableMask == 0, "steam_ice off policy");
    const auto on = steam_ice::currentPolicy(bit(Feature::steamIce));
    expect(on.enabled && on.iceEnableMask == 6 && on.icePenaltyMs == 0, "steam_ice on policy");
}
} // namespace

int main(int argc, char** argv) {
    return runTests(argc, argv,
                    {{"wire", wireFraming},
                     {"kinds", kindTable},
                     {"switches", switchParsing},
                     {"caps-codec", capsCodec},
                     {"caps-negotiation", capsNegotiation},
                     {"quotas", quotas},
                     {"link-lanes", linkLanes},
                     {"link-limits", linkLimits},
                     {"link-fence", linkFence},
                     {"link-passthrough", linkPassthrough},
                     {"link-caps", linkCaps},
                     {"channel", channelFacade},
                     {"experimental-kinds", experimentalKinds},
                     {"diagnostics-off", diagnosticsOff},
                     {"trace-writer", traceWriter},
                     {"mark-catalog", markCatalog},
                     {"lab-show", labShow},
                     {"dedicated-host", dedicatedHost},
                     {"roster", rosterView},
                     {"last-server", lastServer},
                     {"product-defaults", productDefaults},
                     {"mark-colors", markColors},
                     {"steam-invites", steamInvites},
                     {"world", worldRules},
                     {"pause-row", pauseRow},
                     {"hud", hudRules},
                     {"hud-lease", hudLease},
                     {"code-patch", codePatch},
                     {"steam-ice", steamIce}});
}
