#pragma once
#include "net/protocol.h"
#include <chrono>
#include <optional>
#include <deque>

namespace isaac::lan {
// A relay preserves sample age: broadcasting an old value is not a measurement.
class LatencySample {
  public:
    using Clock = std::chrono::steady_clock;
    static constexpr auto lifetime = std::chrono::seconds(3);
    static constexpr auto reportInterval = std::chrono::milliseconds(500);
    static constexpr std::uint16_t unknown = 65535, maximum = unknown - 1;

  private:
    int milliseconds = -1;
    std::optional<Clock::time_point> measuredAt;

  public:
    void record(int value, Clock::time_point at = Clock::now()) {
        if (value < 0) {
            *this = {};
            return;
        }
        milliseconds = std::min<int>(value, maximum);
        measuredAt = at;
    }
    int value(Clock::time_point now = Clock::now()) const {
        return measuredAt && now - *measuredAt < lifetime ? milliseconds : -1;
    }
    void write(Writer& writer, Clock::time_point now = Clock::now()) const {
        const auto ms = value(now);
        writer.u16(ms < 0 ? unknown : ms);
        writer.u16(
            ms < 0
                ? 0
                : std::chrono::duration_cast<std::chrono::milliseconds>(now - *measuredAt).count());
    }
    static LatencySample read(Reader& reader, Clock::time_point now = Clock::now(),
                              std::uint16_t* wireAge = nullptr) {
        const auto ms = reader.u16(), age = reader.u16();
        if (wireAge)
            *wireAge = age;
        LatencySample result;
        if (ms != unknown)
            result.record(ms, now - std::chrono::milliseconds(age));
        return result;
    }
};
// For a guest, repeated host reports age the same RTT. A smaller age
// identifies a newly measured echo without changing the wire protocol.
class RouteLatencyWindow {
    using Clock = LatencySample::Clock;
    static constexpr auto window = std::chrono::seconds(9);
    static constexpr std::size_t limit = 8;
    std::optional<std::uint16_t> previousAge;
    std::deque<std::pair<Clock::time_point, int>> samples;

  public:
    void observe(int rtt, std::uint16_t age, Clock::time_point now) {
        if (rtt < 0) {
            previousAge.reset();
            return;
        }
        if (!previousAge || age < *previousAge) {
            if (samples.size() == limit)
                samples.pop_front();
            samples.emplace_back(now - std::chrono::milliseconds(age), rtt);
        }
        previousAge = age;
    }
    struct Stats {
        int samples = 0, minimum = -1, p50 = -1, p95 = -1;
    };
    Stats stats(Clock::time_point now = Clock::now()) const {
        std::array<int, limit> values{};
        values.fill(LatencySample::unknown);
        int count = 0;
        for (const auto& [when, rtt] : samples)
            if (now - when < window)
                values[count++] = rtt;
        if (!count)
            return {};
        std::sort(values.begin(), values.end());
        return {count, values[0], (values[(count - 1) / 2] + values[count / 2]) / 2,
                values[(95 * count + 99) / 100 - 1]};
    }
};
} // namespace isaac::lan
