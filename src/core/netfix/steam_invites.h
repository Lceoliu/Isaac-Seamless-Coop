#pragma once
#include <array>
#include <atomic>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

// Switch steam_invites: a Steam join request for an Isaac LAN room never reaches the game's own
// Online Play code (outer docs/STEAM_PATH.md, section 10).
//
// Steam hands a join request to every subscriber in the process: an accepted invite or
// steam://joinlobby (GameLobbyJoinRequested_t, callback 333), a friend's "Join game"
// (GameRichPresenceJoinRequested_t, 337, connect string "+connect_lobby <lobby>"), and, when the
// game was not running, the command line "+connect_lobby <lobby>". Upstream's Steam rooms
// (net/steam_rooms.cpp) and the game's own Online Play both act on it; only one of them gets the
// lobby. src/netfix/steam_invites.cpp holds the game's copy of each request here, judges the lobby
// by its metadata, and then drops it (an Isaac LAN room: the game never learns of it) or hands it
// to the game unchanged (any other lobby: official Online Play is unaffected, only later).
//
// This header is the portable part: what a request carries, how a lobby is judged, when a held
// request is released.
namespace isaac::netfix::steam_invites {
// Upstream's room marker (net/steam_rooms.cpp, `marker` and `kind`): every Isaac LAN room of any
// version carries it, from creation on.
inline constexpr std::string_view markerKey = "isaac_lan", markerValue = "room-v1";
// Steam callback IDs and payload sizes (Steamworks SDK, Windows packing).
inline constexpr int lobbyInvite = 333, presenceJoin = 337, lobbyDataUpdate = 505;
inline constexpr std::size_t lobbyInviteSize = 16, presenceJoinSize = 264, lobbyDataSize = 24;
inline constexpr std::string_view connectPrefix = "+connect_lobby ";
// A request still unjudged after this long goes to the game: the same bound upstream's rooms give
// their own invite lookup (net/steam_rooms.cpp callTimeout), so a room that upstream recognises in
// time is never also handed to the game.
inline constexpr std::int64_t holdLimitMs = 25000;
// The lobby upstream's rooms entered last, created or joined (seam S96 in net/steam_rooms.cpp,
// which also writes it to the run log as steam_lobby=lobby_id=<ID>); the lab's invites read it.
inline std::atomic<std::uint64_t>& enteredLobby() {
    static std::atomic<std::uint64_t> value{0};
    return value;
}
// Requests held at once; more than this go to the game at once (the old behaviour).
inline constexpr std::size_t maxHeld = 8;

enum class Source : std::uint8_t { invite, presence, launch };
inline const char* name(Source source) {
    return source == Source::invite ? "invite" : source == Source::presence ? "presence" : "launch";
}

// "+connect_lobby <decimal ID>" (the whole text), else 0.
inline std::uint64_t lobbyFromConnect(std::string_view text) {
    if (!text.starts_with(connectPrefix))
        return 0;
    text.remove_prefix(connectPrefix.size());
    if (text.empty() || text.size() > 20)
        return 0;
    std::uint64_t value = 0;
    for (const char c : text) {
        if (c < '0' || c > '9')
            return 0;
        const std::uint64_t digit = static_cast<std::uint64_t>(c - '0');
        if (value > (UINT64_MAX - digit) / 10)
            return 0;
        value = value * 10 + digit;
    }
    return value;
}
// The lobby a join request names: 333 starts with the lobby's SteamID; 337 carries the friend's
// SteamID and then a NUL-terminated connect string. 0 for anything else (not ours to judge).
inline std::uint64_t lobbyOf(int callback, const void* data, std::size_t size) {
    if (!data)
        return 0;
    std::uint64_t lobby = 0;
    if (callback == lobbyInvite && size >= lobbyInviteSize) {
        std::memcpy(&lobby, data, sizeof(lobby));
        return lobby;
    }
    if (callback == presenceJoin && size >= presenceJoinSize) {
        const auto* connect = static_cast<const char*>(data) + 8;
        const auto* end = static_cast<const char*>(std::memchr(connect, '\0', 256));
        return end ? lobbyFromConnect({connect, static_cast<std::size_t>(end - connect)}) : 0;
    }
    return 0;
}

// What the lobby's metadata says so far.
enum class Verdict : std::uint8_t { unknown, ours, foreign, failed };
// marker: the lobby's value for markerKey ("" when absent or not loaded); keys: how many metadata
// keys Steam holds for it (0 until the lobby's data has arrived).
inline Verdict judge(std::string_view marker, int keys) {
    if (marker == markerValue)
        return Verdict::ours;
    return keys > 0 ? Verdict::foreign : Verdict::unknown;
}

// How a held request ended. Only `ours` keeps it from the game.
enum class Outcome : std::uint8_t { ours, foreign, timeout, lookupFailed, gone };
inline const char* name(Outcome outcome) {
    switch (outcome) {
    case Outcome::ours:
        return "ours";
    case Outcome::foreign:
        return "foreign";
    case Outcome::timeout:
        return "timeout";
    case Outcome::lookupFailed:
        return "lookup_failed";
    default:
        return "gone";
    }
}
inline bool deliver(Outcome outcome) {
    return outcome != Outcome::ours && outcome != Outcome::gone;
}

struct Request {
    Source source = Source::invite;
    std::uint64_t lobby = 0;
    std::int64_t since = 0; // milliseconds, the caller's clock
    std::array<std::uint8_t, presenceJoinSize> bytes{};
    std::size_t size = 0;
    void* target = nullptr; // the game's callback the request belongs to (null: a launch request)
    bool asked = false;     // the lobby's data was requested
    bool answered = false;  // Steam answered that request (LobbyDataUpdate_t for the lobby)
};
struct Finished {
    Request request;
    Outcome outcome;
};

class Gate {
    std::vector<Request> held;

  public:
    // False: not held, the caller hands it to the game now (no lobby named, or too many held).
    bool hold(const Request& request) {
        if (!request.lobby || held.size() >= maxHeld)
            return false;
        held.push_back(request);
        return true;
    }
    // Steam answered a data request for this lobby (LobbyDataUpdate_t with lobby == member).
    void answered(std::uint64_t lobby) {
        for (auto& request : held)
            if (request.lobby == lobby && request.asked)
                request.answered = true;
    }
    // The game's callback went away: its requests can no longer be delivered.
    std::vector<Finished> forget(const void* target) {
        std::vector<Finished> done;
        std::erase_if(held, [&](const Request& request) {
            if (request.target != target || !target)
                return false;
            done.push_back({request, Outcome::gone});
            return true;
        });
        return done;
    }
    // look(Request&) -> Verdict: may ask Steam for the lobby's data (and set `asked`); `failed`
    // when that request could not be made. A request ends when it is judged, when Steam answered
    // without the marker, or at holdLimitMs.
    template <class Look> std::vector<Finished> step(std::int64_t now, Look look) {
        std::vector<Finished> done;
        std::erase_if(held, [&](Request& request) {
            const auto verdict = look(request);
            std::optional<Outcome> outcome;
            if (verdict == Verdict::ours)
                outcome = Outcome::ours;
            else if (verdict == Verdict::foreign ||
                     (verdict == Verdict::unknown && request.answered))
                outcome = Outcome::foreign;
            else if (verdict == Verdict::failed)
                outcome = Outcome::lookupFailed;
            else if (now - request.since >= holdLimitMs)
                outcome = Outcome::timeout;
            if (!outcome)
                return false;
            done.push_back({request, *outcome});
            return true;
        });
        return done;
    }
    std::size_t size() const {
        return held.size();
    }
};

// The game's command line without "+connect_lobby <lobby>" (the pair the game's own start-up looks
// for, case-insensitively, at any position). Returns the lobby (0: nothing to take out) and the
// positions kept, in order.
template <class Equal>
std::uint64_t launchLobby(int argc, const char* const* argv, Equal equalNoCase,
                          std::vector<int>& kept) {
    kept.clear();
    std::uint64_t lobby = 0;
    for (int i = 0; i < argc; ++i) {
        if (i > 0 && i + 1 < argc && argv[i] && argv[i + 1] &&
            equalNoCase(argv[i], connectPrefix.substr(0, connectPrefix.size() - 1))) {
            const auto id = lobbyFromConnect(std::string(connectPrefix) + argv[i + 1]);
            if (id) {
                lobby = id;
                ++i;
                continue;
            }
        }
        kept.push_back(i);
    }
    return lobby;
}
} // namespace isaac::netfix::steam_invites
