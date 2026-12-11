#pragma once
#include "core/netfix/diag.h"
#include <array>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <filesystem>
#include <fstream>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

// The diagnostics sink: stamps each event with the clock, keeps the little state the events
// need (newest sampled input, newest applied view, newest logic tick, presented frames) and
// queues it; a background thread formats JSON lines and appends them to one file.
//
// File: a header line, then one line per event (format in netfix/README.md). The header waits
// until the first event shows the role (host or client), at most `roleTimeout`: without a session
// no such event ever comes, so the header is then written with role "none" and a later
// {"e":"role","role":...} line names the role if a session starts after all.
// Bounded: at most `maxQueued` events wait for the writer and at most `maxBytes` are written;
// anything beyond is dropped and counted in the final line.
namespace isaac::netfix::diag {
class TraceWriter final : public Sink {
  public:
    struct Options {
        std::filesystem::path path;
        std::string build, switches, clockName = "steady_clock";
        std::uint32_t pid = 0;
        std::int64_t frequency = 1; // clock ticks per second
        std::int64_t (*clock)() = nullptr;
        std::uint64_t maxBytes = std::uint64_t{256} << 20;
        std::size_t maxQueued = std::size_t{1} << 20;
        std::chrono::milliseconds interval{100};
        std::chrono::milliseconds roleTimeout{5000};
    };
    struct Totals {
        std::uint64_t written = 0, dropped = 0, bytes = 0;
    };
    explicit TraceWriter(Options options);
    ~TraceWriter() override;
    TraceWriter(const TraceWriter&) = delete;
    TraceWriter& operator=(const TraceWriter&) = delete;
    void record(Record record) override;
    // Writes everything queued, the header if still missing and the final line; joins the thread.
    void close();
    // At process exit (the writer thread is already gone): writes what is queued from the calling
    // thread without waiting for any lock or thread. Safe to call once; close() afterwards only
    // joins.
    void flushAtExit();
    Totals totals() const;
    const char* role() const;

  private:
    void run();
    std::string header() const;
    std::string roleLine() const;
    Options options;
    mutable std::mutex mutex;
    std::condition_variable wake;
    std::vector<Record> queue, pending;
    std::ofstream file;
    Totals counts;
    int roleValue = 0; // 0 unknown, 1 host, 2 client
    bool stopping = false, closed = false, headerWritten = false, exitFlushed = false;
    int headerRole = 0; // the role the file has named so far
    std::uint32_t lastSampled = 0, lastApplied = 0, lastTick = 0, frames = 0;
    std::array<std::uint32_t, 4> updates{}; // playerUpdate, intercepted, halfUpdate, intercepted
    std::int64_t secondStart = 0;
    std::thread worker;
};

// One JSON line (without the newline) for a stamped record; times in clock ticks.
std::string format(const Record& record);
} // namespace isaac::netfix::diag
