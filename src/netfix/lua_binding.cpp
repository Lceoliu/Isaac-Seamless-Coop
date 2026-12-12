#include "netfix/runtime_seam.h"
#include "core/netfix/dedicated_host.h"
#include "core/netfix/features.h"
#include "core/netfix/last_server.h"
#include "core/netfix/roster.h"
#include "core/netfix/ui.h"
#include "diagnostics/runtime_log.h"
#include "net/netfix/channel.h"
#include "netfix/diag/trace_session.h"
#include "netfix/lab/lab_hooks.h"
#include "netfix/product.h"
#include "netfix/product_names.h"
#include "netfix/steam_invites.h"
#include "netfix/switches.h"
#include "netfix/world/world.h"
#include "netfix/pause/pause_row.h"
#include "netfix/hud/hud.h"
#include "netfix/text/text.h"
#include "net/network_io.h"
#include <windows.h>
#include <algorithm>
#include <atomic>
#include <filesystem>
#include <fstream>
#include <string>

// The `netfix` native table (native.netfix in the bridge, i.e. _IsaacLan.netfix):
//   version                          netfix build version string
//   product                          true in the product build (src/netfix/product.h)
//   product_name, product_name_zh    the names a player sees (netfix/PRODUCT)
//   enabled(name)                    local switch from netfix.ini
//   effective(name[, slot])          see netfix::effective
//   announced(name[, slot])          the peer listed this capability on the channel, whatever the
//                                    local switch says: a guest asks about its host (no slot), the
//                                    host about the guest in that seat; false without a link or
//                                    before the peer's list arrived (see netfix::announced)
//   send(slot, kind, bytes[, reliable]) -> ok, reason (experimental kinds need
//                                    [features] experimental_kinds, see netfix::scriptSend)
//   receive()                        -> slot, kind, bytes, reliable (nothing when empty)
//   counters(slot)                   -> table of link counters (nothing without a link)
//   trace(name, slot, v1..v8)        -> recorded: a mark in the diagnostics trace
//                                    ([features] diagnostics, see netfix/diag/trace_session.h)
//   kind(kind)                       -> "experimental", or the registered name of a kind Lua may
//                                    send; nothing for other kinds
//   sampled()                        -> the input sequence this end sampled last (seam S29)
//   sequence(slot)                   -> host: the newest input sequence received from that seat
//                                    (the one its next logic step takes); nothing otherwise
//   lab()                            -> true when the game runs in the isolated lab profile (lab
//                                    knobs of our Lua modules are refused otherwise)
//   lab_steam_self(), lab_steam_invite(account)   lab profile only: this account's SteamID64 as
//                                    text; invite one account to the Steam room entered last
//                                    (netfix/steam_invites.h). Outside the lab "" and false
//   loading()                        -> host: the guest seats it still waits for to load (bit
//                                    mask; seam S100); 0 on a guest
//   hidden_seats()                   -> the seats the roster view hides (bit mask;
//   core/netfix/roster.h)
//   last_server()                    -> address, name of the server joined last (switch ui; our
//                                    file isaac-lan/netfix-last-server.txt); nothing without one
//   remember_server(address, name)   -> saved: replaces that record (core/netfix/last_server.h
//                                    validates both; nothing else is ever written there)
//   world_blueprint, world_rooms, world_templates, room_reset, world_retain
//                                    switch world: native room placement (netfix/world/world.h)
//   pause_row(on[, close])           a mode's own row in the native pause menu, local display and
//                                    input only (netfix/pause/pause_row.h; Repentance+ only)
//   hud_hide, hud_boss_dy, hud_badge, hud_map_banner
//                                    switch autochess: engine HUD parts a mode hides or moves on
//                                    this end, local display only (netfix/hud/hud.h; Repentance+
//                                    only)
//   text(category, key[, language])  switch autochess: the game's localised text, or nil
//                                    (netfix/text/text.h; Repentance+ only)
// No function registers a callback; with every switch off they only report "off".
namespace isaac::netfix {
namespace {
lua::API lua{};
lan::Session* (*currentSession)() = nullptr;
Inbox inbox;
std::atomic<std::uint32_t> lastSampled{0};

Route route() {
    Route result;
    auto* session = currentSession ? currentSession() : nullptr;
    if (!session)
        return result;
    result.host = session->isHost();
    for (unsigned slot = 0; slot < result.links.size(); ++slot)
        if (auto* pipe = session->netfixPipe(slot))
            result.links[slot] = &pipe->netfix;
    return result;
}

std::optional<unsigned> slotArgument(lua_State* L, int index) {
    const auto value = lua.checkInteger(L, index);
    if (value < 0 || value >= static_cast<long long>(party::maxPlayers))
        return {};
    return static_cast<unsigned>(value);
}

int enabled(lua_State* L) {
    const auto feature = findFeature(lua.checkString(L, 1, nullptr));
    lua.pushBoolean(L, feature && switches().enabled(*feature));
    return 1;
}

int effectiveFeature(lua_State* L) {
    const auto feature = findFeature(lua.checkString(L, 1, nullptr));
    std::optional<unsigned> slot;
    if (lua.getTop(L) >= 2) {
        slot = slotArgument(L, 2);
        if (!slot) {
            lua.pushBoolean(L, false);
            return 1;
        }
    }
    lua.pushBoolean(L, feature && effective(route(), *feature, slot));
    return 1;
}

int announcedFeature(lua_State* L) {
    const auto feature = findFeature(lua.checkString(L, 1, nullptr));
    std::optional<unsigned> slot;
    if (lua.getTop(L) >= 2) {
        slot = slotArgument(L, 2);
        if (!slot) {
            lua.pushBoolean(L, false);
            return 1;
        }
    }
    lua.pushBoolean(L, feature && announced(route(), *feature, slot));
    return 1;
}

int sendMessage(lua_State* L) {
    const auto slot = slotArgument(L, 1);
    const auto kind = lua.checkInteger(L, 2);
    std::size_t size = 0;
    const auto* bytes = lua.checkString(L, 3, &size);
    const bool reliable = lua.getTop(L) >= 4 && lua.toBoolean(L, 4);
    auto result = SendResult::badSlot;
    if (kind <= 0 || kind >= 0xff)
        result = SendResult::badKind;
    else if (slot)
        result = scriptSend(route(), *slot, static_cast<std::uint8_t>(kind),
                            {reinterpret_cast<const std::uint8_t*>(bytes), size}, reliable,
                            Clock::now());
    lua.pushBoolean(L, result == SendResult::queued);
    lua.pushString(L, std::string(name(result)).c_str());
    return 2;
}

int receiveMessage(lua_State* L) {
    auto message = inbox.take(route());
    if (!message)
        return 0;
    lua.pushInteger(L, message->slot);
    lua.pushInteger(L, message->frame.kind);
    lua.pushLString(L, reinterpret_cast<const char*>(message->frame.payload.data()),
                    message->frame.payload.size());
    lua.pushBoolean(L, message->frame.reliable);
    return 4;
}

// trace(name, slot, v1, ..., v8) -> recorded: a Lua mark in the diagnostics trace.
int traceMark(lua_State* L) {
    const auto* name = lua.checkString(L, 1, nullptr);
    const auto slot = lua.checkInteger(L, 2);
    double values[8]{};
    const int count = std::min(lua.getTop(L) - 2, 8);
    for (int i = 0; i < count; ++i)
        values[i] = lua.checkNumber(L, i + 3);
    lua.pushBoolean(L, slot >= 0 && slot < 256 &&
                           diag::mark(name, static_cast<unsigned>(slot), values,
                                      static_cast<unsigned>(std::max(count, 0))));
    return 1;
}

int kindName(lua_State* L) {
    const auto value = lua.checkInteger(L, 1);
    if (value <= 0 || value >= 0xff)
        return 0;
    const auto id = static_cast<std::uint8_t>(value);
    if (kinds::experimental(id)) {
        lua.pushString(L, "experimental");
        return 1;
    }
    const auto* kind = kinds::find(id);
    if (!kind || kind->owner != kinds::Owner::script)
        return 0;
    lua.pushString(L, std::string(kind->name).c_str());
    return 1;
}

int sampled(lua_State* L) {
    lua.pushInteger(L, lastSampled.load(std::memory_order_relaxed));
    return 1;
}

int sequence(lua_State* L) {
    const auto slot = slotArgument(L, 1);
    auto* session = currentSession ? currentSession() : nullptr;
    if (!slot || !session || !session->isHost())
        return 0;
    lua.pushInteger(L, session->inputSequences()[*slot]);
    return 1;
}

// The roster view's hidden seats (core/netfix/roster.h): a dedicated host hides its own seat 0. The
// host decides by its own switch; a guest by what its host announced on the channel.
unsigned hiddenSeats() {
    auto* session = currentSession ? currentSession() : nullptr;
    if (!session)
        return 0;
    if (session->isHost())
        return roster::hostHidden(dedicated::enabled());
    return announced(route(), Feature::dedicatedHost) ? 1u : 0u;
}

// The guest seats the host still waits for to load (0 on a guest or without a session).
int loadingSeats(lua_State* L) {
    auto* session = currentSession ? currentSession() : nullptr;
    lua.pushInteger(L, session ? session->netfixLoading() : 0);
    return 1;
}
int hiddenSeatsMask(lua_State* L) {
    lua.pushInteger(L, roster::hidden());
    return 1;
}

// <game>/isaac-lan/<name>, next to netfix.ini and upstream's config.ini and connection.txt.
std::filesystem::path ownFile(const wchar_t* name) {
    wchar_t executable[1024] = {};
    const auto length = GetModuleFileNameW(nullptr, executable, 1024);
    if (!length || length >= 1024)
        return {};
    return std::filesystem::path(executable).parent_path() / L"isaac-lan" / name;
}

// Two fixed, local menu files; no game option or Steam state is modified.
int onlineFile(lua_State* L) {
    const std::string key = lua.checkString(L, 1, nullptr);
    const auto path = ownFile(key == "servers" ? L"online-servers.tsv" : L"online-settings.txt");
    if (lua.getTop(L) > 1) {
        std::size_t size = 0;
        const char* value = lua.checkString(L, 2, &size);
        std::ofstream out(path, std::ios::binary | std::ios::trunc);
        out.write(value, size).flush();
        lua.pushBoolean(L, out.good());
    } else {
        std::ifstream in(path, std::ios::binary);
        const std::string value{std::istreambuf_iterator<char>(in), {}};
        lua.pushLString(L, value.data(), value.size());
    }
    return 1;
}

int onlineMods(lua_State* L) {
    namespace fs = std::filesystem;
    const auto profile = logging::currentLaunch().parent_path().parent_path().parent_path();
    const bool enabled = GetPrivateProfileIntW(L"Options", L"EnableMods", 1,
                                               (profile / L"options.ini").c_str()) != 0;
    lua.createTable(L, 0, 0);
    int i = 0;
    const auto root = ownFile(L"unused").parent_path().parent_path() / L"mods";
    if (enabled && fs::is_directory(root)) {
        for (const auto& dir : fs::directory_iterator(root)) {
            if (!dir.is_directory() || fs::exists(dir.path() / L"disable.it"))
                continue;
            std::ifstream f(dir.path() / L"metadata.xml", std::ios::binary);
            if (!f && !fs::exists(dir.path() / L"main.lua") && !fs::exists(dir.path() / L"content"))
                continue;
            const std::string xml{std::istreambuf_iterator<char>(f), {}};
            auto field = [&](std::string tag) {
                const auto open = "<" + tag + ">", close = "</" + tag + ">";
                const auto a = xml.find(open);
                if (a == std::string::npos)
                    return std::string{};
                const auto b = xml.find(close, a + open.size());
                return b == std::string::npos ? std::string{}
                                              : xml.substr(a + open.size(), b - a - open.size());
            };
            auto name = field("name");
            if (name.empty()) {
                const auto utf = dir.path().filename().u8string();
                name.assign(utf.begin(), utf.end());
            }
            lua.createTable(L, 0, 2);
            lua.pushString(L, name.c_str());
            lua.setField(L, -2, "name");
            lua.pushString(L, field("version").c_str());
            lua.setField(L, -2, "version");
            lua.rawSetI(L, -2, ++i);
        }
    }
    lua.pushBoolean(L, enabled);
    return 2;
}
int lastServer(lua_State* L) {
    const auto path = ownFile(L"netfix-last-server.txt");
    if (path.empty())
        return 0;
    std::ifstream file(path, std::ios::binary);
    if (!file)
        return 0;
    std::string text(last_server::maxFile + 1, '\0');
    file.read(text.data(), static_cast<std::streamsize>(text.size()));
    text.resize(static_cast<std::size_t>(file.gcount()));
    const auto record = last_server::parse(text);
    if (!record)
        return 0;
    lua.pushString(L, record->address.c_str());
    lua.pushString(L, record->name.c_str());
    return 2;
}

int rememberServer(lua_State* L) {
    std::size_t addressSize = 0, nameSize = 0;
    const auto* address = lua.checkString(L, 1, &addressSize);
    const auto* name = lua.getTop(L) >= 2 ? lua.checkString(L, 2, &nameSize) : "";
    const last_server::Record record{std::string(address, addressSize),
                                     std::string(name, nameSize)};
    const auto path = ownFile(L"netfix-last-server.txt");
    bool saved = false;
    if (last_server::valid(record) && !path.empty()) {
        std::ofstream out(path, std::ios::binary | std::ios::trunc);
        saved = static_cast<bool>(out << last_server::format(record));
    }
    if (!saved)
        logging::write("netfix_last_server_save=FAIL");
    lua.pushBoolean(L, saved);
    return 1;
}

int labProfile(lua_State* L) {
    lua.pushBoolean(L, lab::isolatedProfile());
    return 1;
}
// Lab profile only (the two-machine Steam tests): this account's SteamID64 as text ("" when Steam
// is not bound), and an invite of one account to the room entered last.
int labSteamSelf(lua_State* L) {
    const auto self = lab::isolatedProfile() ? steam_invites::labSelf() : 0;
    lua.pushString(L, self ? std::to_string(self).c_str() : "");
    return 1;
}
int labSteamInvite(lua_State* L) {
    const char* text = lua.checkString(L, 1, nullptr);
    std::uint64_t account = 0;
    for (const char* c = text; c && *c >= '0' && *c <= '9'; ++c)
        account = account * 10 + static_cast<std::uint64_t>(*c - '0');
    lua.pushBoolean(L, lab::isolatedProfile() && steam_invites::labInvite(account));
    return 1;
}

int counters(lua_State* L) {
    const auto slot = slotArgument(L, 1);
    auto* link = slot ? linkFor(route(), *slot) : nullptr;
    if (!link)
        return 0;
    const auto values = link->counters();
    lua.createTable(L, 0, 24);
    values.each([&](const char* key, std::uint64_t value) {
        lua.pushInteger(L, static_cast<long long>(value));
        lua.setField(L, -2, key);
    });
    lua.pushBoolean(L, link->active());
    lua.setField(L, -2, "active");
    return 1;
}

void configure() {
    static bool configured = false;
    if (configured)
        return;
    configured = true;
    loadSwitches();
    std::string summary;
    for (std::size_t i = 0; i < features.size(); ++i)
        summary += (i ? "," : "") + std::string(features[i].name) +
                   (switches().enabled(static_cast<Feature>(i)) ? ":on" : ":off");
    diag::start(switches().enabled(Feature::diagnostics), summary);
}
} // namespace

// netfix.ini sits next to Isaac LAN's config.ini (<game>/isaac-lan/). It is read
// once per process; changes apply after a restart, like config.ini.
void loadSwitches() {
    static bool loaded = false;
    if (loaded)
        return;
    loaded = true;
    wchar_t executable[1024] = {};
    const auto length = GetModuleFileNameW(nullptr, executable, 1024);
    std::string source;
    bool found = false;
    if (length && length < 1024) {
        const auto folder = std::filesystem::path(executable).parent_path() / L"isaac-lan";
        std::ifstream file(folder / L"seamless-coop.ini", std::ios::binary);
        if (!file && !std::filesystem::exists(folder / L"seamless-coop.ini"))
            file.open(folder / L"netfix.ini", std::ios::binary); // preserve pre-release settings
        if (file) {
            found = true;
            source.resize(65536);
            file.read(source.data(), source.size());
            source.resize(static_cast<std::size_t>(file.gcount()));
        }
    }
    // Product build: no netfix.ini yet = the switches the package ships; the file is written once
    // so the player sees and owns it. Test builds keep "missing = everything off".
    const char* state = found ? "present" : "absent";
    if (!found && product::enabled) {
        source = product::defaultSwitches;
        state = "product_defaults";
        if (length && length < 1024) {
            const auto path = std::filesystem::path(executable).parent_path() / L"isaac-lan" /
                              L"seamless-coop.ini";
            std::ofstream out(path, std::ios::binary);
            if (out << source)
                state = "product_defaults_written";
        }
    }
    auto parsed = parseSwitches(source);
    // Product installation with the player's own file: a switch the file does not name takes the
    // shipped value (features.h withProductDefaults). Not in the lab profile, whose runs write the
    // switches they want and rely on "missing = off".
    if (found && product::enabled && !lab::isolatedProfile()) {
        const auto shipped = parseSwitches(product::defaultSwitches);
        const auto merged = withProductDefaults(parsed, shipped);
        if (merged != parsed.enabled) {
            std::string added;
            for (std::size_t i = 0; i < features.size(); ++i)
                if ((merged & ~parsed.enabled) >> i & 1)
                    added += (added.empty() ? "" : ",") + std::string(features[i].name);
            logging::write("netfix_config_defaults=" + added);
            state = "present_with_product_defaults";
        }
        parsed.enabled = merged;
    }
    switches().set(parsed.enabled);
    // The mode's room templates as a mod folder, before the game lists its mods (bootstrap reaches
    // this through steam_invites::install).
    for (const auto& warning : parsed.warnings)
        logging::write("netfix_config_warning=" + warning);
    std::string summary;
    for (std::size_t i = 0; i < features.size(); ++i)
        summary += (i ? "," : "") + std::string(features[i].name) +
                   ((parsed.enabled >> i) & 1 ? ":on" : ":off");
    logging::write(std::string("netfix_build=") + NETFIX_SESSION_VERSION + " product=" +
                   (product::enabled ? "1" : "0") + " config=" + state + " features=" + summary);
}

// For netfix/host_half_input.cpp: the live session, as the native table sees it.
lan::Session* liveSession() {
    return currentSession ? currentSession() : nullptr;
}

void logNegotiated(const lan::Session& session) {
    const bool host = session.isHost();
    for (unsigned slot = 0; slot < party::maxPlayers; ++slot) {
        auto* pipe = session.netfixPipe(slot);
        if (!pipe || !pipe->netfix.takeNegotiated())
            continue;
        const auto peer = pipe->netfix.peerFeatures().value_or(0);
        const auto local = announced(switches().enabled());
        auto names = [](FeatureMask mask) {
            std::string list;
            for (std::size_t i = 0; i < features.size(); ++i)
                if (mask >> i & 1)
                    list += (list.empty() ? "" : ",") + std::string(features[i].name);
            return list.empty() ? std::string("none") : list;
        };
        const auto both = (peer & bit(Feature::channel)) ? (local & peer) : 0;
        logging::write("netfix_caps seat=" + std::to_string(slot) +
                       " role=" + (host ? "host" : "guest") + " local=" + names(local) +
                       " peer=" + names(peer) + " effective=" + names(both));
    }
}

void inputSampled(std::uint32_t sequence) {
    lastSampled.store(sequence, std::memory_order_relaxed);
}

bool bind(lua_State* L, lua::Module module, lan::Session* (*current)()) {
    configure();
    if (!lua.load(module, {lua::Symbol::createTable, lua::Symbol::rawSetI, lua::Symbol::pushClosure,
                           lua::Symbol::setField, lua::Symbol::pushString, lua::Symbol::pushLString,
                           lua::Symbol::pushBoolean, lua::Symbol::pushInteger,
                           lua::Symbol::checkInteger, lua::Symbol::checkString,
                           lua::Symbol::toBoolean, lua::Symbol::getTop, lua::Symbol::checkNumber}))
        return false;
    currentSession = current;
    roster::source = hiddenSeats;
    ui::marksSource = [] { return switches().enabled(Feature::ui); };
    lua.createTable(L, 0, 16);
    lua.pushString(L, NETFIX_SESSION_VERSION);
    lua.setField(L, -2, "version");
    lua.pushBoolean(L, product::enabled);
    lua.setField(L, -2, "product");
    lua.pushString(L, product::name);
    lua.setField(L, -2, "product_name");
    lua.pushString(L, product::displayVersion);
    lua.setField(L, -2, "display_version");
    lua.pushString(L, product::nameZh);
    lua.setField(L, -2, "product_name_zh");
    for (const auto& [key, function] : {std::pair<const char*, lua::Function>{"enabled", enabled},
                                        {"effective", effectiveFeature},
                                        {"announced", announcedFeature},
                                        {"send", sendMessage},
                                        {"receive", receiveMessage},
                                        {"counters", counters},
                                        {"trace", traceMark},
                                        {"kind", kindName},
                                        {"sampled", sampled},
                                        {"sequence", sequence},
                                        {"lab", labProfile},
                                        {"lab_steam_self", labSteamSelf},
                                        {"lab_steam_invite", labSteamInvite},
                                        {"hidden_seats", hiddenSeatsMask},
                                        {"loading", loadingSeats},
                                        {"online_file", onlineFile},
                                        {"online_mods", onlineMods},
                                        {"last_server", lastServer},
                                        {"remember_server", rememberServer}}) {
        lua.pushClosure(L, function, 0);
        lua.setField(L, -2, key);
    }
    // world_blueprint, world_rooms, world_templates, room_reset, world_retain (netfix/world).
    if (!world::bind(L, module))
        return false;
    // pause_row (netfix/pause).
    if (!pause_row::bind(L, module))
        return false;
    // hud_* (netfix/hud).
    if (!hud::bind(L, module))
        return false;
    // text (netfix/text).
    if (!text::bind(L, module))
        return false;
    lua.setField(L, -2, "netfix");
    return true;
}
} // namespace isaac::netfix
