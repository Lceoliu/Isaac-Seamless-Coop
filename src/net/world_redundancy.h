#pragma once
#include "net/world_shards.h"
#include <chrono>

namespace isaac::lan {
// Receiver evidence, not application ACK gaps: a slow game thread may skip
// intact views. Reduce parity only after sustained clean shard delivery.
class WorldRedundancy {
  public:
    using Clock = std::chrono::steady_clock;
    static constexpr auto feedbackExpiry = std::chrono::seconds(2);
    static constexpr auto cleanInterval = std::chrono::seconds(3);
    static constexpr std::uint32_t cleanViews = 90;

  private:
    WorldShards::Quality previous;
    std::optional<Clock::time_point> received;
    Clock::time_point cleanAt{};
    std::uint32_t clean = 0;

    // netfix-seam:begin S189 wan_transport: sliding-window 0/1/2 parity replacing 90-view reset
    std::optional<bool> wanOverride;
    netfix::wan::LossWindow lossWindow;
    bool wanActive() const {
        return wanOverride.value_or(netfix::wan::enabled());
    }

  public:
    void setWanTransport(bool value) {
        wanOverride = value;
    }
    void penalize(Clock::time_point now) {
        clean = 0;
        cleanAt = now;
        if (wanActive())
            lossWindow.penalize(now);
    }
    void observe(WorldShards::Quality value, Clock::time_point now) {
        if (value.repaired > value.completed)
            throw std::runtime_error("Invalid shard quality");
        if (value.completed < previous.completed || value.repaired < previous.repaired ||
            value.discarded < previous.discarded)
            return; // Reordered cumulative feedback.
        if (wanActive()) {
            const auto completedDelta = value.completed - previous.completed;
            const auto repairedDelta = value.repaired - previous.repaired;
            const auto discardedDelta = value.discarded - previous.discarded;
            lossWindow.record(completedDelta + discardedDelta, repairedDelta + discardedDelta, now);
        } else if (!received || now - *received >= feedbackExpiry ||
                   value.repaired != previous.repaired || value.discarded != previous.discarded)
            penalize(now);
        else
            clean += value.completed - previous.completed;
        previous = value;
        received = now;
    }
    std::size_t parity(Clock::time_point now) const {
        if (!received || now - *received >= feedbackExpiry)
            return WorldShards::parityShards;
        if (wanActive())
            return lossWindow.parity(now);
        return clean >= cleanViews && now - cleanAt >= cleanInterval ? 1
                                                                     : WorldShards::parityShards;
    }
    // netfix-seam:end S189
};
} // namespace isaac::lan
