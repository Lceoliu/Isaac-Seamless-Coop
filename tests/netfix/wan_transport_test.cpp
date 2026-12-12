// Unit tests for Feature::wanTransport (A1, A3, A5, B2, B3, D2-bulk) and switch-OFF parity.
#include "core/netfix/features.h"
#include "core/netfix/wan_transport.h"
#include "core/record_delta.h"
#include "core/zstd.h"
#include "net/messages.h"
#include "net/netfix/caps.h"
#include "net/netfix/kinds.h"
#include "net/netfix/link.h"
#include "net/world_pacing.h"
#include "net/world_redundancy.h"
#include "net/world_shards.h"
#include "support/combat_records.h"
#include "test_support.h"
#ifndef WAN_TRANSPORT_PORTABLE_ONLY
#include "net/compression.h"
#include "net/network_io.h"
#include "net/session.h"
#include "net/world_transfer.h"
#include "support/account_datagrams.h"
#include <windows.h>
#endif
#define ZSTD_STATIC_LINKING_ONLY
#include <zstd.h>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <memory>
#include <random>
#include <vector>

using namespace isaac;
using namespace isaac::lan;
using namespace isaac::netfix;
using namespace std::chrono_literals;

namespace {
struct SwitchGuard {
    FeatureMask previous;
    explicit SwitchGuard(FeatureMask mask) : previous(switches().enabled()) {
        switches().set(mask);
    }
    ~SwitchGuard() {
        switches().set(previous);
    }
};

std::vector<std::uint8_t> makeStableBundle(std::span<const std::uint8_t> stable,
                                           std::span<const std::uint8_t> body) {
    Writer w(Message::world, sizeof(std::uint32_t) + stable.size() + body.size());
    w.bytes.clear();
    w.blob(stable);
    w.bytes.insert(w.bytes.end(), body.begin(), body.end());
    return std::move(w.bytes);
}

struct CaptureSink final : Sink {
    struct Packet {
        std::uint8_t channel;
        std::vector<std::uint8_t> bytes;
        bool reliable;
    };
    std::vector<Packet> packets;
    bool send(std::uint8_t channel, std::span<const std::uint8_t> data, bool reliable) override {
        packets.push_back({channel, {data.begin(), data.end()}, reliable});
        return true;
    }
};

void switchesAndCaps() {
    SwitchGuard guard(0);
    require(features.size() == 16, "Unexpected feature catalog size");
    require(findFeature("wan_transport") == Feature::wanTransport, "Missing wan_transport");
    require(findFeature("fast_publish") == Feature::fastPublish, "Missing fast_publish");
    require(findFeature("dedicated_isolation") == Feature::dedicatedIsolation,
            "Missing dedicated_isolation");
    require((localOnly & bit(Feature::fastPublish)) != 0, "fast_publish must be localOnly");
    require((localOnly & bit(Feature::wanTransport)) == 0, "wan_transport must be announced");
    require((localOnly & bit(Feature::dedicatedIsolation)) == 0,
            "dedicated_isolation must be announced");

    const auto parsed = parseSwitches("[features]\nchannel = true\nwan_transport = "
                                      "true\nfast_publish = true\ndedicated_isolation = true\n");
    require(parsed.warnings.empty(), "Valid switches produced warnings");
    require((parsed.enabled & bit(Feature::wanTransport)) != 0, "wan_transport not parsed");
    require((parsed.enabled & bit(Feature::fastPublish)) != 0, "fast_publish not parsed");
    require((parsed.enabled & bit(Feature::dedicatedIsolation)) != 0,
            "dedicated_isolation not parsed");
    require((announced(parsed.enabled) & bit(Feature::wanTransport)) != 0,
            "wan_transport missing from announced mask");
    require((announced(parsed.enabled) & bit(Feature::fastPublish)) == 0,
            "fast_publish leaked into announced mask");

    require(!kinds::accepted(0x26, true) && !kinds::accepted(0x27, true),
            "Duel-only kinds are not registered by the standalone platform");

    // Host and guest negotiate wan_transport cleanly through netfix::Link caps.
    Link host, guest;
    CaptureSink toGuest, toHost;
    const auto now = Clock::time_point{} + 1h;
    switches().set(bit(Feature::channel) | bit(Feature::wanTransport));
    host.service(true, 0, false, now, toGuest);
    guest.service(false, 0, false, now, toHost);
    for (unsigned round = 0; round < 3; ++round) {
        for (const auto& p : toHost.packets)
            host.receive(p.bytes, p.channel, true, true, 0, now);
        toHost.packets.clear();
        for (const auto& p : toGuest.packets)
            guest.receive(p.bytes, p.channel, true, false, 0, now);
        toGuest.packets.clear();
        host.service(true, 0, false, now, toGuest);
        guest.service(false, 0, false, now, toHost);
    }
    require(wan::negotiated(host.peerFeatures()) && wan::negotiated(guest.peerFeatures()),
            "Both peers with wan_transport did not negotiate it");

    // Mixed peer: guest without wan_transport -> host must not treat it as negotiated.
    Link host2, guest2;
    CaptureSink toGuest2, toHost2;
    switches().set(bit(Feature::channel) | bit(Feature::wanTransport));
    host2.service(true, 0, false, now, toGuest2);
    switches().set(bit(Feature::channel));
    guest2.service(false, 0, false, now, toHost2);
    for (unsigned round = 0; round < 3; ++round) {
        switches().set(bit(Feature::channel) | bit(Feature::wanTransport));
        for (const auto& p : toHost2.packets)
            host2.receive(p.bytes, p.channel, true, true, 0, now);
        toHost2.packets.clear();
        host2.service(true, 0, false, now, toGuest2);
        switches().set(bit(Feature::channel));
        for (const auto& p : toGuest2.packets)
            guest2.receive(p.bytes, p.channel, true, false, 0, now);
        toGuest2.packets.clear();
        guest2.service(false, 0, false, now, toHost2);
    }
    switches().set(bit(Feature::channel) | bit(Feature::wanTransport));
    require(!wan::negotiated(host2.peerFeatures()), "Mixed peer falsely negotiated wan_transport");
}

void a1DependencyAndBundle() {
    SwitchGuard guard(0);
    std::vector<int> ids(600);
    for (unsigned i = 0; i < ids.size(); ++i)
        ids[i] = static_cast<int>(i + 1);
    const auto irfBase = isaac::tests::records::frame(ids, 1);
    std::reverse(ids.begin(), ids.end());
    const auto irfNext = isaac::tests::records::frame(ids, 23);
    std::mt19937 rng(99);
    std::vector<std::uint8_t> stable(4096);
    for (auto& b : stable)
        b = static_cast<std::uint8_t>(rng());
    const auto bundled = makeStableBundle(stable, irfNext);

    const auto plainSplit = wan::splitStableBundle(irfNext);
    require(!plainSplit.bundled && plainSplit.body.size() == irfNext.size(),
            "Raw IRF\\1 misidentified as a stable bundle");
    const auto bundleSplit = wan::splitStableBundle(bundled);
    require(bundleSplit.bundled && bundleSplit.stable.size() == stable.size() &&
                bundleSplit.body.size() == irfNext.size() &&
                core::record_delta::framed(bundleSplit.body),
            "Bundled IRF\\1 was not unwrapped");

    // Inline stable suppression: OFF keeps upstream (inlines whenever baseline!=rev),
    // ON suppresses once reliable Envelope::dependency is sent until lostStateAge elapses.
    require(!wan::shouldSuppressInlineStable(false, true, 1, 2, 2, true, 50ms, 500ms),
            "Switch OFF suppressed inline stable");
    require(wan::shouldSuppressInlineStable(true, true, 1, 2, 1, true, 0ms, 500ms),
            "Switch ON did not suppress when dependency was queued on this pass");
    require(!wan::shouldSuppressInlineStable(true, true, 1, 2, 1, false, 0ms, 500ms),
            "Switch ON suppressed even though previous reliable dependency blocked new send");
    require(wan::shouldSuppressInlineStable(true, true, 1, 2, 2, false, 200ms, 500ms),
            "Switch ON did not suppress before lostStateAge");
    require(!wan::shouldSuppressInlineStable(true, true, 1, 2, 2, false, 500ms, 500ms),
            "Switch ON failed to fall back to inline stable after lostStateAge");

#ifndef WAN_TRANSPORT_PORTABLE_ONLY
    StateCompression codec;
    switches().set(0);
    const auto offCompressed = codec.compressWorld(bundled, irfBase);
    require(offCompressed.front() == StateCompression::zstdPrefix,
            "Switch OFF unexpectedly emitted bundled record delta");
    require(codec.expandWorld(offCompressed, irfBase) == bundled, "Switch OFF failed round-trip");

    switches().set(bit(Feature::wanTransport));
    const auto onCompressed = codec.compressWorld(bundled, irfBase);
    require(onCompressed.front() == 8 && onCompressed.size() < offCompressed.size(),
            "Switch ON bypassed record_delta on bundled stable frame");
    require(codec.expandWorld(onCompressed, irfBase) == bundled,
            "Switch ON failed bundled record delta expand");

    // Following unbundled frame against bundled baseline must also stay on record_delta!
    const auto irfAfter = isaac::tests::records::frame(ids, 3);
    const auto afterCompressed = codec.compressWorld(irfAfter, bundled);
    require(afterCompressed.front() == StateCompression::recordsPrefix,
            "Bundled baseline poisoned subsequent unbundled record_delta");
    require(codec.expandWorld(afterCompressed, bundled) == irfAfter,
            "Unbundled frame against bundled baseline failed expand");
#endif
}

void a3Pacing() {
    SwitchGuard guard(0);
    require(std::abs(wan::pacingAllowanceMs(100, 20.0) - 75.0) < 1e-6,
            "Dynamic allowance formula mismatch");
    require(wan::pacingAllowanceMs(20, 2.0) == 25.0, "Dynamic allowance floor below 25 ms");

    // Switch OFF: 25 ms hardcoded allowance, immediate decrease on queued window, 0.75 factor.
    {
        switches().set(0);
        WorldPacing pacing;
        auto now = WorldPacing::Clock::time_point{};
        pacing.delivery(4000, 50, 100, now);
        now += 200ms;
        pacing.delivery(16000, 250, 140, now); // Closes first window; starts next window at 140.
        now += 200ms;
        // RTT stays at 140 ms (within dynamic 100*0.35=35ms, but > hardcoded 25ms).
        pacing.delivery(28000, 450, 140, now);
        require(pacing.bytesPerSecond() < WorldPacing::initialRate,
                "Switch OFF did not use hardcoded 25 ms allowance");
        const auto offRate = pacing.bytesPerSecond();
        pacing.congested(now + 250ms);
        require(std::abs(pacing.bytesPerSecond() - offRate * 0.75) < 1.0,
                "Switch OFF did not use 0.75 decrease factor");
    }

    // Switch ON: EWMA jitter, dynamic allowance, non-increasing delivery gate, 0.85 decrease,
    // 1.20 probeGain.
    {
        switches().set(bit(Feature::wanTransport));
        WorldPacing pacing;
        auto now = WorldPacing::Clock::time_point{};
        pacing.delivery(4000, 50, 100, now);
        now += 200ms;
        // RTT=130ms <= 100 + max(25, 35 + 2*jitter) -> not queued, and saturated -> probes at
        // 1.20.
        const auto saturatedBytes =
            static_cast<std::uint64_t>(0.75 * WorldPacing::initialRate * 0.2);
        pacing.delivery(4000 + saturatedBytes, 250, 130, now);
        require(std::abs(pacing.bytesPerSecond() - WorldPacing::initialRate * 1.20) < 1.0,
                "Switch ON did not use 1.20 probeGain or dynamic allowance");

        // Open a queued window (RTT=220ms) where delivery IS increasing (non-increasing gate
        // blocks decrease):
        now += 200ms;
        pacing.delivery(4000 + saturatedBytes + 60000, 450, 220, now); // Starts 220ms window.
        const auto preQueueRate = pacing.bytesPerSecond();
        now += 200ms;
        pacing.delivery(4000 + saturatedBytes + 60000 + 70000, 650, 220, now);
        require(pacing.bytesPerSecond() >= preQueueRate,
                "Switch ON decreased rate despite increasing delivery");

        // Next queued window with non-increasing delivery triggers 0.85 decrease:
        const auto beforeDecrease = pacing.bytesPerSecond();
        now += 200ms;
        pacing.delivery(4000 + saturatedBytes + 60000 + 70000 + 8000, 850, 220, now);
        require(pacing.bytesPerSecond() < beforeDecrease &&
                    std::abs(pacing.bytesPerSecond() - beforeDecrease * 0.85) < 1.0,
                "Switch ON did not apply 0.85 multiplicative decrease on queued + flat delivery");
    }
}

void b2AdaptiveParity() {
    SwitchGuard guard(0);
    const std::vector<std::uint8_t> payload(6144, 0x33);

    // Switch OFF: parity=0 is clamped to 1, and WorldRedundancy resets on 1 repaired view.
    switches().set(0);
    require(WorldShards::redundancy(payload.size(), 0) == 1, "Switch OFF allowed parity=0");
    {
        WorldRedundancy offPolicy;
        auto now = WorldRedundancy::Clock::time_point{};
        for (unsigned i = 0; i <= 6; ++i)
            offPolicy.observe({i * 15, 0, 0}, now + i * 500ms);
        require(offPolicy.parity(now + 3s) == 1, "Switch OFF failed clean step-down to 1");
        offPolicy.observe({91, 1, 0}, now + 3500ms);
        require(offPolicy.parity(now + 3500ms) == 2,
                "Switch OFF failed hair-trigger reset on repaired view");
    }

    // Switch ON: parity=0 sends data-only shards and reconstructs cleanly.
    switches().set(bit(Feature::wanTransport));
    require(WorldShards::redundancy(payload.size(), 0) == 0, "Switch ON did not allow parity=0");
    require(WorldShards::redundancy(1024, 0) == 0,
            "Switch ON did not allow parity=0 for small views");
    require(WorldShards::packetCount(payload.size(), 0) == 6,
            "Switch ON parity=0 packet count included parity");
    {
        std::size_t count = 0;
        WorldShards receiver;
        std::optional<std::vector<std::uint8_t>> decoded;
        WorldShards::send(
            7, payload,
            [&](std::span<const std::uint8_t> pkt) {
                ++count;
                if (auto out = receiver.receive(pkt))
                    decoded = std::move(out);
            },
            0);
        require(count == 6 && decoded && *decoded == payload,
                "Switch ON parity=0 shard round-trip failed");
    }

    // Switch ON: sliding-window loss thresholds (<0.3% -> 0, 0.3%-3% -> 1, >3% -> 2).
    {
        WorldRedundancy onPolicy;
        auto now = WorldRedundancy::Clock::time_point{};
        onPolicy.observe({30, 0, 0}, now);
        require(onPolicy.parity(now) == 1, "Initial 30 clean views did not allow 1 parity");
        onPolicy.observe({60, 0, 0}, now + 500ms);
        require(onPolicy.parity(now + 500ms) == 0, "60 clean views (<0.3%) did not drop to 0");

        // 1 repaired view out of 400 = 0.25% < 0.3% -> stays at 0 (no hair-trigger reset!).
        onPolicy.observe({400, 1, 0}, now + 1s);
        require(onPolicy.parity(now + 1s) == 0,
                "Single repair under 0.3% hair-trigger reset parity");

        // 2% loss (0.3%..3%) -> 1 parity.
        WorldRedundancy midLoss;
        midLoss.observe({100, 2, 0}, now);
        require(midLoss.parity(now) == 1, "2% loss did not select 1 parity");

        // >3% loss -> 2 parity.
        WorldRedundancy highLoss;
        highLoss.observe({100, 4, 0}, now);
        require(highLoss.parity(now) == 2, "4% loss did not select 2 parity");
    }
}

void b3D2BulkAndZstd() {
    SwitchGuard guard(0);
    require(wan::bulkSendLimits(false, true).maxChunks == 8 &&
                wan::bulkSendLimits(false, true).maxQueuedBytes == 16384,
            "Switch OFF bulk limits changed");
    require(wan::bulkSendLimits(true, true).maxChunks == 2 &&
                wan::bulkSendLimits(true, true).maxQueuedBytes == 8192,
            "Switch ON checkpoint bulk limits wrong");
    require(wan::bulkSendLimits(true, false).maxChunks == 8 &&
                wan::bulkSendLimits(true, false).maxQueuedBytes == 16384,
            "Switch ON non-checkpoint bulk limits changed");

    // Zstd checksum flag: OFF enforces checksum=1, ON skips checksum=1 and accepts both.
    std::vector<std::uint8_t> data(8192);
    for (std::size_t i = 0; i < data.size(); ++i)
        data[i] = static_cast<std::uint8_t>((i * 17) & 0xff);
    isaac::compression::Zstd zstd;

    switches().set(0);
    const auto withChecksum = zstd.compress(data, maxWorldSize);
    ZSTD_frameHeader header{};
    require(ZSTD_getFrameHeader(&header, withChecksum.data(), withChecksum.size()) == 0 &&
                header.checksumFlag == 1,
            "Switch OFF omitted Zstd checksum");

    switches().set(bit(Feature::wanTransport));
    const auto noChecksum = zstd.compress(data, maxWorldSize);
    require(ZSTD_getFrameHeader(&header, noChecksum.data(), noChecksum.size()) == 0 &&
                header.checksumFlag == 0,
            "Switch ON did not skip Zstd checksum");
    require(zstd.expand(noChecksum, data.size(), maxWorldSize) == data,
            "Switch ON failed to expand checksum-free frame");
    require(zstd.expand(withChecksum, data.size(), maxWorldSize) == data,
            "Switch ON rejected checksummed frame");

    switches().set(0);
    rejects([&] { zstd.expand(noChecksum, data.size(), maxWorldSize); },
            "Switch OFF accepted checksum-free Zstd frame");

#ifndef WAN_TRANSPORT_PORTABLE_ONLY
    // WorldTransfer comparisonInterval: 30 OFF vs 180 ON.
    auto runComparisons = [](bool wan) {
        switches().set(wan ? bit(Feature::wanTransport) : 0);
        WorldTransfer sender, receiver;
        StateCompression codec;
        std::mt19937 random(401);
        std::vector<std::uint8_t> bytes(50000);
        for (auto& b : bytes)
            b = static_cast<std::uint8_t>(random());
        unsigned comparisons = 0;
        for (unsigned tick = 0; tick < 200; ++tick) {
            bytes[tick] ^= 0x55;
            WorldState s;
            s.tick = tick;
            s.epoch = 1;
            s.connected = 3;
            s.bytes = bytes;
            sender.publish(std::move(s));
            auto pkt = sender.next(codec, 40);
            require(pkt.has_value(), "WorldTransfer stalled");
            comparisons += sender.trace.full != 0;
            Reader r(std::span(pkt->bytes).subspan(1));
            auto restored = receiver.receive(r, codec);
            require(restored && restored->bytes == bytes, "WorldTransfer round-trip failed");
            require(sender.acknowledge(1, tick), "WorldTransfer acknowledge failed");
        }
        return comparisons;
    };
    const unsigned offComp = runComparisons(false);
    const unsigned onComp = runComparisons(true);
    require(offComp >= 6 && onComp <= 2,
            "comparisonInterval did not increase from 30 to 180 under wan_transport");
#endif
}

void a5ReceiptAndPiggyback() {
    SwitchGuard guard(0);
    require(wan::receiptResendInterval(false) == 100ms, "Switch OFF receipt cadence changed");
    require(wan::receiptResendInterval(true) == 250ms, "Switch ON receipt cadence != 250 ms");

    for (bool hasRoom : {false, true}) {
        for (unsigned recentCount = 0; recentCount <= 4; ++recentCount) {
            InputSample sample{42, {}, std::nullopt};
            if (hasRoom)
                sample.room = InputRoom{1, 5, 0, 2, true};
            std::vector<InputEvent> events;
            for (unsigned i = 0; i < recentCount; ++i) {
                InputSample es{30 + i, {}, std::nullopt};
                es.input.triggered = 1;
                if (i % 2 == 0)
                    es.room = InputRoom{1, 5, 0, 2, false};
                events.push_back({10 + i, es});
            }
            auto msg = inputMessage(sample, events).bytes;
            const auto base = wan::inputMessageBaseSize(msg);
            require(base && *base == msg.size(), "inputMessageBaseSize mismatch");
            const auto original = msg;
            const auto applied = wan::makeAppliedMessage(7, 123);
            require(wan::appendPiggybackedApplied(msg, applied),
                    "Failed to append applied receipt");
            require(msg.size() == original.size() + 8, "Unexpected piggybacked input size");
            const auto extracted = wan::extractPiggybackedApplied(msg);
            require(extracted && extracted->epoch == 7 && extracted->tick == 123 && msg == original,
                    "Piggybacked applied extraction corrupted Message::input");
        }
    }

#ifndef WAN_TRANSPORT_PORTABLE_ONLY
    // End-to-end Session over AccountDatagrams with wan_transport + channel enabled:
    // verifies caps negotiation, dependency suppression, piggybacked applied receipts, and UDP
    // path.
    switches().set(bit(Feature::channel) | bit(Feature::wanTransport));
    auto bus = std::make_shared<AccountDatagrams::Network>();
    const std::uint64_t owner = 0x110000100000010, guestId = owner + 1;
    const LobbyAccess access{{0}, {}, {0}};
    Session host("0.6.0"), guest("0.6.0");
    require(host.host(0, "wan-test", {}, access,
                      std::make_shared<AccountDatagrams>(bus, owner, owner, owner)),
            "Session host failed");
    require(guest.join({}, 0, "wan-test", {}, {}, access,
                       std::make_shared<AccountDatagrams>(bus, owner, guestId, guestId)),
            "Session join failed");
    auto pollBoth = [&] {
        host.poll();
        guest.poll();
        require(host.phase() != Phase::failed && guest.phase() != Phase::failed,
                "Session failed during wan_transport test");
    };
    for (int i = 0; i < 400 && (guest.phase() != Phase::lobby || host.players() != 2); ++i) {
        pollBoth();
        Sleep(5);
    }
    require(guest.phase() == Phase::lobby && host.players() == 2, "Lobby handshake timed out");
    // Ensure netfix caps negotiated wan_transport on both sides.
    for (int i = 0; i < 200; ++i) {
        pollBoth();
        const auto* hp = host.netfixPipe(1);
        const auto* gp = guest.netfixPipe(0);
        if (hp && gp && wan::negotiated(hp->netfix.peerFeatures()) &&
            wan::negotiated(gp->netfix.peerFeatures()))
            break;
        Sleep(5);
    }
    require(host.netfixPipe(1) && wan::negotiated(host.netfixPipe(1)->netfix.peerFeatures()),
            "Host did not negotiate wan_transport");
    require(guest.netfixPipe(0) && wan::negotiated(guest.netfixPipe(0)->netfix.peerFeatures()),
            "Guest did not negotiate wan_transport");

    Start start;
    start.seed = "12345678";
    start.characters = {0, 0};
    require(host.start(start), "Session start failed");
    for (int i = 0; i < 200 && guest.phase() != Phase::running; ++i) {
        pollBoth();
        Sleep(5);
    }
    require(host.ready() && guest.ready(), "Session ready failed");
    for (int i = 0; i < 200; ++i) {
        pollBoth();
        if (host.take().has_value())
            break;
        guest.submit(0, InputFrame{});
        host.submit(0, InputFrame{});
        Sleep(5);
    }

    // Stream 12 world views with bundled IRF\1 + constant dependency; verify stable arrives cleanly
    // and inputs + piggybacked applied receipts advance verifiedTick().
    std::vector<int> ids(120);
    for (unsigned i = 0; i < ids.size(); ++i)
        ids[i] = static_cast<int>(i + 1);
    const std::vector<std::uint8_t> stable(20000, 0x77);
    for (std::uint32_t tick = 0; tick < 12; ++tick) {
        host.submit(tick + 1, InputFrame{});
        guest.submit(tick + 1, InputFrame{});
        for (int s = 0; s < 100 && !host.take(); ++s) {
            pollBoth();
            Sleep(5);
        }
        WorldState state;
        state.tick = tick;
        state.connected = 3;
        state.bytes = isaac::tests::records::frame(ids, tick + 1);
        state.stable = stable;
        require(host.publish(1, state), "Host publish failed");
        std::optional<WorldState> received;
        for (int s = 0; s < 200 && !received; ++s) {
            pollBoth();
            received = guest.takeState();
            Sleep(5);
        }
        require(received && received->bytes == state.bytes && received->stable == stable,
                "Guest received corrupted world/dependency under wan_transport");
        guest.applied(tick);
        host.completed(tick);
    }
    for (int s = 0; s < 200 && host.resources().inFlightStates != 0; ++s) {
        pollBoth();
        Sleep(5);
    }
    require(host.resources().inFlightStates == 0,
            "Host failed to retire acknowledged world states via piggybacked applied");
    // Verify real UDP host/guest bind cleanly with wan_transport socket buffers.
    Session udpHost("0.6.0"), udpGuest("0.6.0");
    require(udpHost.host(0, "wan-udp", {}, access), "UDP host bind failed with 1 MiB sockbuf");
    require(udpGuest.join("127.0.0.1", udpHost.port(), "wan-udp", {}, {}, access),
            "UDP join failed with 1 MiB sockbuf");
    for (int i = 0; i < 400 && (udpGuest.phase() != Phase::lobby || udpHost.players() != 2); ++i) {
        udpHost.poll();
        udpGuest.poll();
        Sleep(5);
    }
    require(udpGuest.phase() == Phase::lobby && udpHost.players() == 2,
            "UDP lobby handshake failed with wan_transport");
#endif
}
} // namespace

int main(int argc, char** argv) {
    return runTests(argc, argv,
                    {{"switches-and-caps", switchesAndCaps},
                     {"a1-dependency-and-bundle", a1DependencyAndBundle},
                     {"a3-pacing", a3Pacing},
                     {"b2-adaptive-parity", b2AdaptiveParity},
                     {"b3-d2-bulk-and-zstd", b3D2BulkAndZstd},
                     {"a5-receipt-and-piggyback", a5ReceiptAndPiggyback}});
}
