#pragma once
#include "core/netfix/features.h"
#include "core/record_delta.h"
#include "net/protocol.h"
#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <deque>
#include <optional>
#include <span>
#include <vector>

// Pure portable C++20 helpers for Feature::wanTransport (A1, A3, A5, B2, B3, D2-bulk).
namespace isaac::netfix::wan {
inline constexpr double minQueueAllowanceMs = 25.0;
inline constexpr double wanDecreaseFactor = 0.85;
inline constexpr double wanProbeGain = 1.20;
inline constexpr int socketBufferBytes = 1024 * 1024;
inline constexpr unsigned wanComparisonInterval = 180;
inline constexpr auto upstreamReceiptInterval = std::chrono::milliseconds(100);
inline constexpr auto wanReceiptInterval = std::chrono::milliseconds(250);

inline bool enabled() {
    return switches().enabled(Feature::wanTransport);
}

inline bool negotiated(std::optional<FeatureMask> peerFeatures) {
    return switches().enabled(Feature::wanTransport) && switches().enabled(Feature::channel) &&
           peerFeatures && (*peerFeatures & bit(Feature::channel)) &&
           (*peerFeatures & bit(Feature::wanTransport));
}

// Per-connection wire override so a host with wan_transport=true still emits upstream frames
// for a peer whose caps did not negotiate wan_transport.
inline thread_local const bool* wanWireOverride = nullptr;

struct ScopedWanWire {
    const bool* previous;
    bool current;
    explicit ScopedWanWire(bool value) : previous(wanWireOverride), current(value) {
        wanWireOverride = &current;
    }
    ~ScopedWanWire() {
        wanWireOverride = previous;
    }
    ScopedWanWire(const ScopedWanWire&) = delete;
    ScopedWanWire& operator=(const ScopedWanWire&) = delete;
};

inline bool wireEnabled() {
    return wanWireOverride ? *wanWireOverride : enabled();
}

// A1: Unwrap a [u32 stableLen][stable][IRF\1 dynamic] bundle without misidentifying raw IRF\1.
struct SplitWorld {
    std::span<const std::uint8_t> stable;
    std::span<const std::uint8_t> body;
    bool bundled = false;
};

inline SplitWorld splitStableBundle(std::span<const std::uint8_t> data) {
    if (data.size() > 4) {
        const auto len =
            (static_cast<std::size_t>(data[0]) << 24) | (static_cast<std::size_t>(data[1]) << 16) |
            (static_cast<std::size_t>(data[2]) << 8) | static_cast<std::size_t>(data[3]);
        if (len > 0 && len <= data.size() - 4) {
            const auto body = data.subspan(4 + len);
            if (core::record_delta::framed(body))
                return {data.subspan(4, len), body, true};
        }
    }
    return {{}, data, false};
}

inline bool shouldSuppressInlineStable(bool wan, bool hasBaseline,
                                       std::uint32_t acknowledgedRevision,
                                       std::uint32_t dependencyRevision,
                                       std::uint32_t sentDependencyRevision,
                                       bool dependencyComplete,
                                       std::chrono::steady_clock::duration sinceDependencySent,
                                       std::chrono::steady_clock::duration lostStateAge) {
    if (!hasBaseline || acknowledgedRevision == dependencyRevision)
        return true;
    if (!wan)
        return false;
    if (sentDependencyRevision == dependencyRevision)
        return sinceDependencySent < lostStateAge;
    return dependencyComplete;
}

// A3: EWMA RTT jitter estimator and dynamic queue allowance.
class JitterEstimator {
    std::optional<int> lastRtt;
    double ewmaMs = 0.0;

  public:
    double observe(int rtt) {
        if (rtt < 0)
            return ewmaMs;
        if (lastRtt) {
            const double diff = std::abs(static_cast<double>(rtt - *lastRtt));
            ewmaMs += (diff - ewmaMs) * 0.125;
        }
        lastRtt = rtt;
        return ewmaMs;
    }
    double value() const {
        return ewmaMs;
    }
};

inline double pacingAllowanceMs(int baseRtt, double jitterMs) {
    return std::max(minQueueAllowanceMs,
                    std::max(0, baseRtt) * 0.35 + std::max(0.0, jitterMs) * 2.0);
}

// B2: Sliding-window packet/shard loss tracker for adaptive 0 / 1 / 2 parity.
class LossWindow {
  public:
    using Clock = std::chrono::steady_clock;
    static constexpr auto windowDuration = std::chrono::seconds(10);
    static constexpr std::uint32_t minViewsForOneParity = 20;
    static constexpr std::uint32_t minViewsForZeroParity = 60;
    static constexpr double zeroParityLossThreshold = 0.003;
    static constexpr double oneParityLossThreshold = 0.03;

  private:
    struct Sample {
        Clock::time_point at;
        std::uint32_t total;
        std::uint32_t lost;
    };
    std::deque<Sample> samples;
    std::optional<Clock::time_point> lastPenalty;

    void prune(Clock::time_point now) {
        while (!samples.empty() && now - samples.front().at > windowDuration)
            samples.pop_front();
    }

  public:
    void record(std::uint32_t total, std::uint32_t lost, Clock::time_point now) {
        prune(now);
        if (total > 0 || lost > 0)
            samples.push_back({now, std::max(total, lost), lost});
    }
    void penalize(Clock::time_point now,
                  Clock::duration cooldown = std::chrono::milliseconds(500)) {
        if (lastPenalty && now - *lastPenalty < cooldown)
            return;
        lastPenalty = now;
        record(1, 1, now);
    }
    double lossRate(Clock::time_point now) const {
        std::uint64_t total = 0, lost = 0;
        for (const auto& sample : samples)
            if (now - sample.at <= windowDuration) {
                total += sample.total;
                lost += sample.lost;
            }
        return total ? static_cast<double>(lost) / static_cast<double>(total) : 1.0;
    }
    std::size_t parity(Clock::time_point now) const {
        std::uint64_t total = 0, lost = 0;
        for (const auto& sample : samples)
            if (now - sample.at <= windowDuration) {
                total += sample.total;
                lost += sample.lost;
            }
        if (total < minViewsForOneParity)
            return 2;
        const double rate = static_cast<double>(lost) / static_cast<double>(total);
        if (rate > oneParityLossThreshold)
            return 2;
        if (rate >= zeroParityLossThreshold || total < minViewsForZeroParity)
            return 1;
        return 0;
    }
};

// D2-bulk: Checkpoint chunk burst cap under wan_transport.
struct BulkLimits {
    unsigned maxChunks;
    std::size_t maxQueuedBytes;
};

inline BulkLimits bulkSendLimits(bool wan, bool isCheckpoint) {
    if (wan && isCheckpoint)
        return {2, 8192};
    return {8, 16384};
}

// A5: Idle applied receipt cadence and piggybacking onto Message::input.
inline std::chrono::milliseconds receiptResendInterval(bool wan) {
    return wan ? wanReceiptInterval : upstreamReceiptInterval;
}

inline std::optional<std::size_t> inputMessageBaseSize(std::span<const std::uint8_t> bytes) {
    constexpr std::size_t roomFieldsSize = 12;
    constexpr std::size_t sampleHeaderSize = 4 + lan::inputWireSize + 1;
    constexpr unsigned maxRepeatedInputEvents = 4;
    if (bytes.empty() || bytes[0] != static_cast<std::uint8_t>(lan::Message::input))
        return std::nullopt;
    std::size_t pos = 1;
    auto advanceSample = [&](std::size_t& cursor) -> bool {
        if (bytes.size() - cursor < sampleHeaderSize)
            return false;
        const auto hasRoom = bytes[cursor + 4 + lan::inputWireSize];
        if (hasRoom > 1)
            return false;
        cursor += sampleHeaderSize + (hasRoom ? roomFieldsSize : 0);
        return cursor <= bytes.size();
    };
    if (!advanceSample(pos) || pos >= bytes.size())
        return std::nullopt;
    const unsigned count = bytes[pos++];
    if (count > maxRepeatedInputEvents)
        return std::nullopt;
    for (unsigned i = 0; i < count; ++i) {
        if (bytes.size() - pos < 4)
            return std::nullopt;
        pos += 4;
        if (!advanceSample(pos))
            return std::nullopt;
    }
    return pos;
}

inline bool appendPiggybackedApplied(std::vector<std::uint8_t>& inputBytes,
                                     std::span<const std::uint8_t> appliedBytes) {
    if (appliedBytes.size() != 9 ||
        appliedBytes[0] != static_cast<std::uint8_t>(lan::Message::applied) || inputBytes.empty() ||
        inputBytes[0] != static_cast<std::uint8_t>(lan::Message::input) ||
        inputBytes.size() + 8 > lan::maxMessageSize)
        return false;
    inputBytes.insert(inputBytes.end(), appliedBytes.begin() + 1, appliedBytes.end());
    return true;
}

struct PiggybackedApplied {
    std::uint32_t epoch;
    std::uint32_t tick;
};

inline std::optional<PiggybackedApplied>
extractPiggybackedApplied(std::vector<std::uint8_t>& inputBytes) {
    const auto base = inputMessageBaseSize(inputBytes);
    if (!base || inputBytes.size() != *base + 8)
        return std::nullopt;
    auto readU32 = [&](std::size_t at) {
        return (static_cast<std::uint32_t>(inputBytes[at]) << 24) |
               (static_cast<std::uint32_t>(inputBytes[at + 1]) << 16) |
               (static_cast<std::uint32_t>(inputBytes[at + 2]) << 8) |
               static_cast<std::uint32_t>(inputBytes[at + 3]);
    };
    const PiggybackedApplied receipt{readU32(*base), readU32(*base + 4)};
    inputBytes.resize(*base);
    return receipt;
}

inline std::vector<std::uint8_t> makeAppliedMessage(std::uint32_t epoch, std::uint32_t tick) {
    return {static_cast<std::uint8_t>(lan::Message::applied),
            static_cast<std::uint8_t>(epoch >> 24),
            static_cast<std::uint8_t>(epoch >> 16),
            static_cast<std::uint8_t>(epoch >> 8),
            static_cast<std::uint8_t>(epoch),
            static_cast<std::uint8_t>(tick >> 24),
            static_cast<std::uint8_t>(tick >> 16),
            static_cast<std::uint8_t>(tick >> 8),
            static_cast<std::uint8_t>(tick)};
}
} // namespace isaac::netfix::wan
