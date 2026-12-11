#include "netfix/diag/trace_session.h"
#include "core/netfix/trace.h"
#include "diagnostics/runtime_log.h"
#include <windows.h>
#include <cstdlib>
#include <cstring>

namespace isaac::netfix::diag {
namespace {
std::int64_t performanceCounter() {
    LARGE_INTEGER value{};
    QueryPerformanceCounter(&value);
    return value.QuadPart;
}
TraceWriter* writer = nullptr; // lives until the process ends
// Runs when the process exits (this DLL's exit handlers run on detach, after the system has
// stopped the other threads): write what the writer thread had not written yet.
void flushAtExit() {
    if (writer)
        writer->flushAtExit();
}
} // namespace

std::wstring start(bool on, const std::string& switches) {
    if (!on || writer)
        return {};
    const auto launch = logging::currentLaunch();
    if (launch.empty()) {
        logging::write("netfix_trace=OFF no_log_directory");
        return {};
    }
    LARGE_INTEGER frequency{};
    QueryPerformanceFrequency(&frequency);
    TraceWriter::Options options;
    options.path = launch / L"netfix-trace.jsonl";
    options.build = NETFIX_SESSION_VERSION;
    options.switches = switches;
    options.clockName = "QueryPerformanceCounter";
    options.pid = GetCurrentProcessId();
    options.frequency = frequency.QuadPart;
    options.clock = performanceCounter;
    writer = new TraceWriter(std::move(options));
    sink().store(writer, std::memory_order_release);
    std::atexit(flushAtExit);
    logging::write("netfix_trace=" + (launch / L"netfix-trace.jsonl").string());
    return (launch / L"netfix-trace.jsonl").wstring();
}

bool mark(const char* name, unsigned slot, const double* values, unsigned count) {
    if (!active() || !name)
        return false;
    Record record{Event::mark};
    const auto* info = findMark(name);
    if (!info)
        return false;
    record.mark = info->mark;
    record.slot = static_cast<std::uint8_t>(slot);
    for (unsigned i = 0; i < count && i < record.v.size(); ++i)
        record.v[i] = values[i];
    emit(record);
    return true;
}
} // namespace isaac::netfix::diag
