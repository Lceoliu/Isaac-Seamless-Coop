// netfix channel through the real upstream transport: Session, NetworkIo, ENet.
//   route-*  in-memory platform route (the Steam path); no operating-system sockets
//   udp-*    UDP on loopback, direct (LAN) and through a datagram relay
#include "net/session.h"
#include "net/network_io.h"
#include "net/datagram_protocol.h"
#include "net/steam_transport.h"
#include "net/netfix/channel.h"
#include "support/account_datagrams.h"
#include "test_support.h"
#include "udp_relay.h"
#include <steamnetworkingtypes.h>
#include <windows.h>
#include <atomic>
#include <chrono>
#include <memory>
#include <source_location>
#include <string>

using namespace isaac;
using namespace isaac::netfix;
namespace {
constexpr auto version = "0.6.0";
constexpr std::uint64_t owner = 0x110000100000010, guestAccount = owner + 1;
// Character 0 must be unlocked for the host to start a run.
const lan::LobbyAccess access{{0}, {}, {0}};
// Four characters: room for a random pool (route-choice-race).
const lan::LobbyAccess poolAccess{{0, 1, 2, 3}, {}, {0, 1, 2, 3}};

void expect(bool value, const std::string& message,
            const std::source_location location = std::source_location::current()) {
    if (!value)
        throw std::runtime_error(message + " (line " + std::to_string(location.line()) + ")");
}
std::vector<std::uint8_t> bytes(std::string_view text) {
    return {text.begin(), text.end()};
}

// Steam's side of the platform route (net/steam_transport.cpp SocketRoute): every ENet datagram is
// one Steam message, and a received message larger than datagram::mtu is discarded (receive
// returns -2). Records the largest datagram ENet handed the route and every one over the budget.
struct SteamSizes {
    std::atomic<std::size_t> largest{0}, oversized{0}, datagrams{0};
};
struct SteamBudget final : lan::DatagramRoute {
    std::shared_ptr<lan::DatagramRoute> inner;
    std::shared_ptr<SteamSizes> sizes;
    SteamBudget(std::shared_ptr<lan::DatagramRoute> carrier, std::shared_ptr<SteamSizes> record)
        : inner(std::move(carrier)), sizes(std::move(record)) {}
    State state() override {
        return inner->state();
    }
    std::uint64_t localAccount() const override {
        return inner->localAccount();
    }
    std::uint64_t hostAccount() const override {
        return inner->hostAccount();
    }
    std::shared_ptr<DatagramRoute> reconnect() override {
        return std::make_shared<SteamBudget>(inner->reconnect(), sizes);
    }
    int send(std::uint64_t destination, std::span<const std::uint8_t> data) override {
        ++sizes->datagrams;
        auto seen = sizes->largest.load();
        while (data.size() > seen && !sizes->largest.compare_exchange_weak(seen, data.size())) {
        }
        if (data.size() > lan::datagram::mtu)
            ++sizes->oversized;
        return inner->send(destination, data);
    }
    int receive(std::uint64_t& source, std::span<std::uint8_t> data) override {
        const int size = inner->receive(source, data);
        return size > static_cast<int>(lan::datagram::mtu) ? -2 : size;
    }
};

struct Fixture {
    std::shared_ptr<AccountDatagrams::Network> bus = std::make_shared<AccountDatagrams::Network>();
    std::shared_ptr<SteamSizes> steamSizes = std::make_shared<SteamSizes>();
    std::unique_ptr<lan::Session> host = std::make_unique<lan::Session>(version);
    std::unique_ptr<lan::Session> guest = std::make_unique<lan::Session>(version);
    std::unique_ptr<UdpRelay> relay;
    Inbox hostInbox, guestInbox;
    // steam: the platform route with Steam's message budget (SteamBudget).
    enum class Path { route, steam, udp, relayed } path;

    lan::LobbyAccess lobbyAccess;

    explicit Fixture(Path value, FeatureMask enabled, const lan::LobbyAccess& seats = access)
        : path(value), lobbyAccess(seats) {
        switches().set(enabled);
        if (platform())
            expect(host->host(0, "netfix-test", {}, lobbyAccess, account(owner)), "host failed");
        else
            expect(host->host(0, "netfix-test", {}, lobbyAccess), "host failed");
        if (path == Path::relayed)
            relay = std::make_unique<UdpRelay>(host->port());
        join();
    }
    bool platform() const {
        return path == Path::route || path == Path::steam;
    }
    std::shared_ptr<lan::DatagramRoute> account(std::uint64_t id) {
        auto route = std::make_shared<AccountDatagrams>(bus, owner, id, id);
        if (path == Path::steam)
            return std::make_shared<SteamBudget>(route, steamSizes);
        return route;
    }
    void join() {
        if (platform())
            expect(guest->join({}, 0, "netfix-test", {}, {}, lobbyAccess, account(guestAccount)),
                   "join failed");
        else
            expect(guest->join("127.0.0.1", relay ? relay->port : host->port(), "netfix-test", {},
                               {}, lobbyAccess),
                   "join failed");
        until([&] { return guest->phase() == lan::Phase::lobby && host->players() == 2; });
    }
    void poll() {
        for (auto* session : {host.get(), guest.get()}) {
            session->poll();
            if (session->phase() == lan::Phase::failed)
                throw std::runtime_error(session->error());
        }
    }
    template <class F>
    void until(F done, const std::source_location location = std::source_location::current()) {
        const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(10);
        for (;;) {
            poll();
            if (done())
                return;
            if (std::chrono::steady_clock::now() >= deadline)
                throw std::runtime_error("timed out at line " + std::to_string(location.line()));
            Sleep(1);
        }
    }
    static Route route(lan::Session& session) {
        Route result;
        result.host = session.isHost();
        for (unsigned slot = 0; slot < result.links.size(); ++slot)
            if (auto* pipe = session.netfixPipe(slot))
                result.links[slot] = &pipe->netfix;
        return result;
    }
    Route hostRoute() {
        return route(*host);
    }
    Route guestRoute() {
        return route(*guest);
    }
    void negotiated() {
        until([&] {
            return effective(hostRoute(), Feature::channel, 1) &&
                   effective(guestRoute(), Feature::channel);
        });
    }
    // Sends until one copy arrives: a frame sent across a generation change is
    // dropped by design, the next one must get through.
    Received exchange(bool fromHost, std::uint8_t kind, std::string_view text, bool reliable) {
        for (unsigned attempt = 0; attempt < 20; ++attempt) {
            const auto result =
                fromHost ? send(hostRoute(), 1, kind, bytes(text), reliable, Clock::now())
                         : send(guestRoute(), 0, kind, bytes(text), reliable, Clock::now());
            expect(result == SendResult::queued, std::string("send ") + std::string(name(result)));
            const auto deadline = Clock::now() + std::chrono::milliseconds(500);
            while (Clock::now() < deadline) {
                poll();
                auto& inbox = fromHost ? guestInbox : hostInbox;
                if (auto received = inbox.take(fromHost ? guestRoute() : hostRoute()))
                    if (received->frame.payload == bytes(text))
                        return *received;
                Sleep(1);
            }
        }
        throw std::runtime_error("message never arrived: " + std::string(text));
    }
    void start() {
        lan::Start settings;
        settings.seed = "YV039KQF";
        expect(host->start(settings), "start failed");
        until([&] { return guest->phase() == lan::Phase::running; });
        expect(guest->ready() && host->ready(), "players could not ready");
    }
};

void routeOff() {
    Fixture fixture(Fixture::Path::route, 0);
    fixture.start();
    for (unsigned i = 0; i < 200; ++i) {
        fixture.poll();
        Sleep(1);
    }
    for (auto route : {fixture.hostRoute(), fixture.guestRoute()}) {
        auto* link = linkFor(route, route.host ? 1 : 0);
        expect(link && !link->active(), "link active with every switch off");
        CounterValues values = link->counters();
        std::uint64_t total = 0;
        values.each([&](const char*, std::uint64_t value) { total += value; });
        expect(total == 0, "netfix sent, received or dropped something while off");
        expect(send(route, route.host ? 1 : 0, 0xf0, bytes("x"), true, Clock::now()) ==
                   SendResult::inactive,
               "send accepted while off");
    }
    expect(!effective(fixture.guestRoute(), Feature::channel), "effective while off");
}

void routeCaps() {
    Fixture fixture(Fixture::Path::route, bit(Feature::channel));
    fixture.negotiated();
    const auto* guestLink = linkFor(fixture.guestRoute(), 0);
    expect(guestLink->peerFeatures() == bit(Feature::channel), "host list");
    expect(linkFor(fixture.hostRoute(), 1)->peerFeatures() == bit(Feature::channel), "guest list");
}

void messages(Fixture& fixture) {
    fixture.negotiated();
    const auto up = fixture.exchange(false, 0xf0, "guest unreliable", false);
    expect(up.slot == 1 && !up.frame.reliable && up.frame.kind == 0xf0,
           "guest to host, unreliable");
    const auto reliable = fixture.exchange(false, 0xf1, "guest reliable", true);
    expect(reliable.slot == 1 && reliable.frame.reliable, "guest to host, reliable");
    const auto down = fixture.exchange(true, 0xf2, "host reliable", true);
    expect(down.slot == 0 && down.frame.reliable, "host to guest, reliable");
    const auto downUnreliable = fixture.exchange(true, 0xf3, "host unreliable", false);
    expect(downUnreliable.slot == 0 && !downUnreliable.frame.reliable, "host to guest");
    const auto counters = linkFor(fixture.hostRoute(), 1)->counters();
    expect(counters.sentReliable >= 2 && counters.receivedUnreliable >= 1 &&
               counters.droppedMalformed == 0 && counters.sendFailed == 0,
           "host counters");
}

void routeMessages() {
    Fixture fixture(Fixture::Path::route, bit(Feature::channel));
    messages(fixture);
}

void routeFence() {
    Fixture fixture(Fixture::Path::route, bit(Feature::channel));
    fixture.negotiated();
    const auto lobby = fixture.exchange(false, 0xf0, "lobby", true);
    fixture.start();
    const auto running = fixture.exchange(false, 0xf0, "running", true);
    expect(running.frame.fence >= lobby.frame.fence, "the fence went backwards");
    lan::Stage stage{1, 2, 0, 0, false, {}, {}};
    expect(fixture.host->beginStage(stage), "floor change failed");
    fixture.until([&] { return fixture.guest->takeStage().has_value(); });
    const auto floor = fixture.exchange(true, 0xf2, "next floor", true);
    const auto guestFloor = fixture.exchange(false, 0xf0, "next floor up", false);
    expect(floor.frame.fence > running.frame.fence && guestFloor.frame.fence == floor.frame.fence,
           "floor change did not raise the fence on both ends");
    expect(effective(fixture.guestRoute(), Feature::channel) &&
               effective(fixture.hostRoute(), Feature::channel, 1),
           "a floor change undid the negotiation");
}

void routeReconnect() {
    Fixture fixture(Fixture::Path::route, bit(Feature::channel));
    messages(fixture);
    fixture.guest->close();
    fixture.until([&] { return fixture.host->connectedMask() == 1; });
    fixture.guest = std::make_unique<lan::Session>(version);
    fixture.guestInbox = {};
    fixture.join();
    const auto* fresh = linkFor(fixture.guestRoute(), 0);
    expect(fresh && fresh->counters().receivedUnreliable == 0, "reconnect reused a link");
    messages(fixture);
}

// Dedicated host (seams S56-S58): a guest switches between a fixed character and a random pool
// within one round trip of the countdown's start, which takes the unready guest in with whatever
// the host holds. Either the host has not seen the switch yet (it starts with the old choice and
// must read and drop the late choice, S58: the receive loop rejects a message with unread bytes,
// "Trailing protocol data", and the host would remove the guest) or it has, and its lobby echo is
// still unread on the guest when the start is sent. In every order the guest's own check
// (net/session.cpp "Start is outside the selected candidates") passes: it compares the start with
// the host's echo, never with the guest's unsent choice, and the echo travels ahead of the start
// on the same ordered stream.
void routeChoiceRace() {
    const lan::Choice fixed{2, false, 0, {}};
    const lan::Choice pool{1, false, 0, {1, 3}};
    for (const bool toPool : {true, false})
        for (const bool hostSawSwitch : {false, true}) {
            const std::string at = std::string(toPool ? "to pool" : "to fixed") +
                                   (hostSawSwitch ? ", host saw it" : ", host had not");
            Fixture fixture(Fixture::Path::route,
                            bit(Feature::channel) | bit(Feature::dedicatedHost), poolAccess);
            const auto& before = toPool ? fixed : pool;
            const auto& after = toPool ? pool : fixed;
            expect(fixture.guest->choose(before), "first choice: " + at);
            fixture.until([&] { return fixture.guest->choices()[1] == before; });
            expect(fixture.guest->choose(after), "switch: " + at);
            fixture.guest->poll(); // the switch leaves the guest
            if (hostSawSwitch) {
                const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(10);
                while (fixture.host->choices()[1] != after) { // the host alone: echo stays unread
                    fixture.host->poll();
                    expect(std::chrono::steady_clock::now() < deadline, "host never saw it: " + at);
                    Sleep(1);
                }
            }
            expect(fixture.guest->choices()[1] == before, "the guest has not seen an echo: " + at);
            // The countdown's start as runtime::start does it: a pool is resolved (S56), the
            // guest is unready (S57).
            const auto& held = fixture.host->choices()[1];
            lan::Start settings;
            settings.seed = "YV039KQF";
            settings.characters[1] =
                held.candidates.empty() ? held.character : held.candidates.back();
            expect(fixture.host->start(settings), "start: " + at);
            fixture.until([&] { return fixture.guest->phase() == lan::Phase::running; });
            for (unsigned i = 0; i < 50; ++i) {
                fixture.poll(); // throws if either end failed
                Sleep(1);
            }
            expect(fixture.guest->phase() == lan::Phase::running &&
                       fixture.host->connectedMask() == 3,
                   "guest still in the run: " + at);
        }
}

// The product's switches (netfix/netfix.product.ini: channel, victim_hits, victim_contact, ui) and
// the dedicated host's, on the platform route with Steam's message budget (SteamBudget): both ends
// list the same announced capabilities (ui stays local), victim_hits and victim_contact are in
// effect on both ends, the guest sees its host as dedicated, every registered script kind crosses
// on its lane in the lobby and in a run, the largest payload of each lane crosses, and no ENet
// datagram exceeds what a Steam message delivers.
void routeProduct() {
    const FeatureMask product = bit(Feature::channel) | bit(Feature::victimHits) |
                                bit(Feature::victimContact) | bit(Feature::ui) |
                                bit(Feature::dedicatedHost);
    Fixture fixture(Fixture::Path::steam, product);
    fixture.negotiated();
    const FeatureMask listed = announced(product);
    expect(listed == (product & ~bit(Feature::ui)), "ui must stay local");
    expect(linkFor(fixture.guestRoute(), 0)->peerFeatures() == listed, "host list");
    expect(linkFor(fixture.hostRoute(), 1)->peerFeatures() == listed, "guest list");
    for (const auto feature : {Feature::victimHits, Feature::victimContact})
        expect(effective(fixture.guestRoute(), feature) &&
                   effective(fixture.hostRoute(), feature, 1),
               std::string(features[static_cast<unsigned>(feature)].name) + " not in effect");
    expect(netfix::announced(fixture.guestRoute(), Feature::dedicatedHost),
           "the guest does not see a dedicated host");
    const auto crossAll = [&](std::string_view when) {
        for (const auto& kind : kinds::registered) {
            if (kind.owner != kinds::Owner::script)
                continue;
            const bool report =
                kind.id == kinds::victimHitReport || kind.id == kinds::victimContactReport;
            const bool reliable = kind.lane == kinds::Lane::reliable;
            const auto text = std::string(when) + " " + std::string(kind.name);
            const auto received = fixture.exchange(!report, kind.id, text, reliable);
            expect(received.frame.kind == kind.id && received.frame.reliable == reliable &&
                       received.slot == (report ? 1u : 0u),
                   text + " arrived wrong");
        }
        const auto largest = fixture.exchange(true, kinds::victimHitScope,
                                              std::string(wire::maxReliablePayload, 'r'), true);
        expect(largest.frame.payload.size() == wire::maxReliablePayload, "largest reliable");
        const auto single = fixture.exchange(false, kinds::experimentalFirst,
                                             std::string(wire::maxUnreliablePayload, 'u'), false);
        expect(single.frame.payload.size() == wire::maxUnreliablePayload, "largest unreliable");
    };
    crossAll("lobby");
    fixture.start();
    crossAll("running");
    for (const auto* link : {linkFor(fixture.hostRoute(), 1), linkFor(fixture.guestRoute(), 0)}) {
        const auto counters = link->counters();
        expect(counters.droppedMalformed == 0 && counters.droppedVersion == 0 &&
                   counters.droppedKind == 0 && counters.droppedChannel == 0 &&
                   counters.sendFailed == 0,
               "a link dropped or failed a message");
    }
    const auto& sizes = *fixture.steamSizes;
    expect(sizes.datagrams.load() > 0 && sizes.oversized.load() == 0 &&
               sizes.largest.load() <= lan::datagram::mtu,
           "a datagram exceeded Steam's message budget");
    std::puts(("steam budget: " + std::to_string(sizes.datagrams.load()) + " datagrams, largest " +
               std::to_string(sizes.largest.load()) + " bytes, limit " +
               std::to_string(lan::datagram::mtu))
                  .c_str());
}

void udpLan() {
    Fixture fixture(Fixture::Path::udp, bit(Feature::channel));
    messages(fixture);
}

void udpRelay() {
    Fixture fixture(Fixture::Path::relayed, bit(Feature::channel));
    messages(fixture);
    expect(fixture.relay->received.load() > 0, "relay carried nothing");
}

void steamIceOptions() {
    SteamNetworkingConfigValue_t options[2]{};
    expect(lan::steam::buildP2POptions(options, 0) == 0, "steam_ice off emits no options");
    const int count = lan::steam::buildP2POptions(options, bit(Feature::steamIce));
    expect(count == 2, "steam_ice on emits two options");
    expect(options[0].m_eValue == k_ESteamNetworkingConfig_P2P_Transport_ICE_Enable &&
               options[0].m_eDataType == k_ESteamNetworkingConfig_Int32 &&
               options[0].m_val.m_int32 ==
                   (k_nSteamNetworkingConfig_P2P_Transport_ICE_Enable_Private |
                    k_nSteamNetworkingConfig_P2P_Transport_ICE_Enable_Public),
           "steam_ice sets Private|Public ICE candidates");
    expect(options[1].m_eValue == k_ESteamNetworkingConfig_P2P_Transport_ICE_Penalty &&
               options[1].m_eDataType == k_ESteamNetworkingConfig_Int32 &&
               options[1].m_val.m_int32 == 0,
           "steam_ice removes ICE penalty");
}
} // namespace

int main(int argc, char** argv) {
    return runTests(argc, argv,
                    {{"route-off", routeOff},
                     {"route-caps", routeCaps},
                     {"route-messages", routeMessages},
                     {"route-fence", routeFence},
                     {"route-reconnect", routeReconnect},
                     {"route-choice-race", routeChoiceRace},
                     {"route-product", routeProduct},
                     {"udp-lan", udpLan},
                     {"udp-relay", udpRelay},
                     {"steam-ice-options", steamIceOptions}});
}
