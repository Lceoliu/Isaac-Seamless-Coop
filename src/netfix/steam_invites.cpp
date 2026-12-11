#include "netfix/steam_invites.h"
#include "core/netfix/features.h"
#include "core/netfix/steam_invites.h"
#include "diagnostics/runtime_log.h"
#include "engine/imports.h"
#include "net/steam_api.h"
#include "netfix/switches.h"
#include <windows.h>
#include <atomic>
#include <cstring>
#include <mutex>
#include <string>
#include <vector>

namespace isaac::netfix::steam_invites {
namespace {
namespace steam = lan::steam;
using Register = void(__cdecl*)(void*, int);
using Unregister = void(__cdecl*)(void*);
using RunCallbacks = void(__cdecl*)();
using Argc = int*(__cdecl*)();
using Argv = char***(__cdecl*)();
using DataCount = int (*)(void*, steam::Id);
using InviteUser = bool (*)(void*, steam::Id, steam::Id);

Register realRegister = nullptr;
Unregister realUnregister = nullptr;
RunCallbacks realRun = nullptr;
Argc realArgc = nullptr;
Argv realArgv = nullptr;
std::atomic<bool> pumping{false}; // the game's SteamAPI_RunCallbacks went through our import
std::recursive_mutex lock;
Gate gate;

void log(const std::string& line) {
    logging::write("steam_invites=" + line);
}
std::int64_t now() {
    return static_cast<std::int64_t>(GetTickCount64());
}

// The game's 333 / 337 subscriptions, made with our object. `game` is the game's own
// CCallbackBase: the same SDK ABI as steam::Callback (vtable: Run with three arguments, Run, size;
// then the flags byte and the callback ID).
class StandIn final : public steam::Callback {
  public:
    steam::Callback* game;
    StandIn(steam::Callback* original, int id) : Callback(id), game(original) {
        flags = original->flags;
    }
    void callResult(void*, bool, steam::Call) override {}
    void event(void* data) override;
    int size() override {
        return game ? game->size() : 0;
    }
};
std::vector<StandIn*> standIns; // never freed: a few objects for the process' lifetime

StandIn* standInFor(const void* game) {
    for (auto* item : standIns)
        if (item->game == game)
            return item;
    return nullptr;
}
StandIn* inviteTarget() {
    for (auto* item : standIns)
        if (item->game && item->callback == lobbyInvite)
            return item;
    return nullptr;
}

// Lobby data lookups go through upstream's binding of the game's steam_api.dll (net/steam_api.h).
struct Steam {
    steam::Api api;
    bool bound = false;
    DataCount dataCount = nullptr;
    InviteUser invite = nullptr;
    std::int64_t retryAt = 0;
    bool ready() {
        if (bound || now() < retryAt)
            return bound;
        retryAt = now() + 2000;
        if (!api.bind())
            return false;
        auto load = [&](auto& fn, const char* name) {
            auto symbol = GetProcAddress(api.library, name);
            static_assert(sizeof(fn) == sizeof(symbol));
            std::memcpy(&fn, &symbol, sizeof(fn));
            return fn != nullptr;
        };
        if (!load(dataCount, "SteamAPI_ISteamMatchmaking_GetLobbyDataCount"))
            return false;
        load(invite, "SteamAPI_ISteamMatchmaking_InviteUserToLobby");
        bound = true;
        return true;
    }
} steamApi;

// Steam's answer to a lobby data request (LobbyDataUpdate_t: lobby, member, success).
class DataUpdate final : public steam::Callback {
  public:
    DataUpdate() : Callback(lobbyDataUpdate) {}
    void event(void* data) override {
        steam::Id lobby{}, member{};
        std::memcpy(&lobby, data, sizeof(lobby));
        std::memcpy(&member, static_cast<const char*>(data) + 8, sizeof(member));
        if (lobby == member) {
            std::lock_guard guard(lock);
            gate.answered(lobby);
        }
    }
    int size() override {
        return static_cast<int>(lobbyDataSize);
    }
} dataUpdate;
bool listening = false;

Verdict look(Request& request) {
    if (!steamApi.ready())
        return Verdict::unknown;
    if (!listening) {
        steamApi.api.subscribe(&dataUpdate, lobbyDataUpdate);
        listening = true;
    }
    auto& api = steamApi.api;
    const auto* marker = api.get(api.match, request.lobby, markerKey.data());
    const auto verdict = judge(marker ? marker : "", steamApi.dataCount(api.match, request.lobby));
    if (verdict != Verdict::unknown || request.asked)
        return verdict;
    request.asked = true;
    return api.requestData(api.match, request.lobby) ? Verdict::unknown : Verdict::failed;
}

void deliver(const Finished& item) {
    const auto& request = item.request;
    const std::string what = std::string(name(request.source)) +
                             " lobby=" + std::to_string(request.lobby) +
                             " after_ms=" + std::to_string(now() - request.since);
    if (!steam_invites::deliver(item.outcome)) {
        log(std::string(item.outcome == Outcome::ours ? "kept " : "dropped ") + what +
            " reason=" + name(item.outcome));
        return;
    }
    StandIn* target =
        request.source == Source::launch ? inviteTarget() : static_cast<StandIn*>(request.target);
    if (!target || !target->game) {
        log("dropped " + what + " reason=no_game_callback");
        return;
    }
    log("released " + what + " reason=" + name(item.outcome));
    auto bytes = request.bytes;
    target->game->event(bytes.data());
}

void StandIn::event(void* data) {
    if (!game)
        return;
    const std::size_t bytes = callback == lobbyInvite ? lobbyInviteSize : presenceJoinSize;
    const auto lobby = lobbyOf(callback, data, bytes);
    bool held = false;
    if (lobby && pumping.load()) {
        Request request;
        request.source = callback == lobbyInvite ? Source::invite : Source::presence;
        request.lobby = lobby;
        request.since = now();
        std::memcpy(request.bytes.data(), data, bytes);
        request.size = bytes;
        request.target = this;
        std::lock_guard guard(lock);
        held = gate.hold(request);
        if (held)
            log("held " + std::string(name(request.source)) + " lobby=" + std::to_string(lobby));
    }
    if (!held)
        game->event(data);
}

void __cdecl registerCallback(void* object, int id) {
    if (id != lobbyInvite && id != presenceJoin) {
        realRegister(object, id);
        return;
    }
    auto* game = static_cast<steam::Callback*>(object);
    StandIn* standIn;
    {
        std::lock_guard guard(lock);
        standIn = standInFor(game);
        if (!standIn) {
            standIn = new StandIn(game, id);
            standIns.push_back(standIn);
        }
        standIn->flags = game->flags;
    }
    realRegister(standIn, id);
    // The game decides whether to unregister by its own object's flags (SDK CCallback::Unregister).
    game->flags = standIn->flags;
    game->callback = standIn->callback;
    log("subscribed callback=" + std::to_string(id));
}

void __cdecl unregisterCallback(void* object) {
    StandIn* standIn;
    std::vector<Finished> gone;
    {
        std::lock_guard guard(lock);
        standIn = standInFor(object);
        if (standIn)
            gone = gate.forget(standIn);
    }
    if (!standIn) {
        realUnregister(object);
        return;
    }
    realUnregister(standIn);
    auto* game = static_cast<steam::Callback*>(object);
    game->flags = standIn->flags;
    standIn->game = nullptr;
    for (const auto& item : gone)
        deliver(item);
    log("unsubscribed callback=" + std::to_string(standIn->callback));
}

void __cdecl runCallbacks() {
    pumping.store(true);
    realRun();
    std::vector<Finished> done;
    {
        std::lock_guard guard(lock);
        if (!gate.size())
            return;
        done = gate.step(now(), look);
    }
    for (const auto& item : done)
        deliver(item);
}

// The game's command line, read through the UCRT accessors its start-up code calls.
bool argumentsRead = false;
int keptCount = 0;
std::vector<char*> keptArguments;
char** keptPointer = nullptr;
void readArguments() {
    if (argumentsRead)
        return;
    argumentsRead = true;
    const int count = *realArgc();
    char** arguments = *realArgv();
    std::vector<int> kept;
    const auto lobby = launchLobby(
        count, arguments,
        [](const char* a, std::string_view b) {
            return std::strlen(a) == b.size() && _strnicmp(a, b.data(), b.size()) == 0;
        },
        kept);
    if (!lobby)
        return;
    for (const int i : kept)
        keptArguments.push_back(arguments[i]);
    keptArguments.push_back(nullptr);
    keptCount = static_cast<int>(kept.size());
    keptPointer = keptArguments.data();
    Request request;
    request.source = Source::launch;
    request.lobby = lobby;
    request.since = now();
    std::memcpy(request.bytes.data(), &lobby, sizeof(lobby)); // as a 333: lobby, then no friend
    request.size = lobbyInviteSize;
    std::lock_guard guard(lock);
    gate.hold(request);
    log("held launch lobby=" + std::to_string(lobby));
}
int* __cdecl argumentCount() {
    readArguments();
    return keptPointer ? &keptCount : realArgc();
}
char*** __cdecl argumentValues() {
    readArguments();
    return keptPointer ? &keptPointer : realArgv();
}

} // namespace

void install(std::uintptr_t image) {
    loadSwitches();
    if (!switches().enabled(Feature::steamInvites))
        return;
    namespace imports = engine::imports;
    // All three Steam imports or none: a partial set would hold requests that are never released.
    // The originals are taken first, so a replacement that fails later still forwards correctly.
    const struct {
        const char* name;
        void* replacement;
        void** original;
    } steamImports[] = {
        {"SteamAPI_RegisterCallback", reinterpret_cast<void*>(registerCallback),
         reinterpret_cast<void**>(&realRegister)},
        {"SteamAPI_UnregisterCallback", reinterpret_cast<void*>(unregisterCallback),
         reinterpret_cast<void**>(&realUnregister)},
        {"SteamAPI_RunCallbacks", reinterpret_cast<void*>(runCallbacks),
         reinterpret_cast<void**>(&realRun)},
    };
    auto original = [&](const char* name, void** out) {
        const auto* slot = imports::find(image, name);
        *out = slot ? reinterpret_cast<void*>(slot->u1.Function) : nullptr;
        return *out != nullptr;
    };
    for (const auto& item : steamImports)
        if (!original(item.name, item.original)) {
            log(std::string("unavailable reason=missing_import name=") + item.name);
            return;
        }
    for (const auto& item : steamImports)
        if (imports::replace(image, item.name, item.replacement) != imports::Result::replaced) {
            log(std::string("unavailable reason=replace_failed name=") + item.name);
            return;
        }
    std::string launch = "off";
    if (original("__p___argc", reinterpret_cast<void**>(&realArgc)) &&
        original("__p___argv", reinterpret_cast<void**>(&realArgv)) &&
        imports::replace(image, "__p___argc", reinterpret_cast<void*>(argumentCount)) ==
            imports::Result::replaced) {
        if (imports::replace(image, "__p___argv", reinterpret_cast<void*>(argumentValues)) ==
            imports::Result::replaced)
            launch = "on";
        else // both or neither: the count must describe the array the game reads
            imports::replace(image, "__p___argc", reinterpret_cast<void*>(realArgc));
    }
    log("installed launch=" + launch);
}

std::uint64_t labSelf() {
    std::lock_guard guard(lock);
    return steamApi.ready() ? steamApi.api.local : 0;
}

bool labInvite(std::uint64_t account) {
    std::lock_guard guard(lock);
    const auto lobby = enteredLobby().load();
    if (!lobby || !account || !steamApi.ready() || !steamApi.invite)
        return false;
    const bool sent = steamApi.invite(steamApi.api.match, lobby, account);
    log(std::string("lab_invite sent=") + (sent ? "1" : "0"));
    return sent;
}
} // namespace isaac::netfix::steam_invites
