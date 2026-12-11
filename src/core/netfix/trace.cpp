#include "core/netfix/trace.h"
#include <cstdio>
#include <utility>

namespace isaac::netfix::diag {
namespace {
const char* eventName(const Record& r) {
    switch (r.event) {
    case Event::inputSampled:
        return "input_sampled";
    case Event::inputSent:
        return "input_sent";
    case Event::inputReceived:
        return "input_received";
    case Event::inputConsumed:
        return "input_consumed";
    case Event::viewPublished:
        return "view_published";
    case Event::viewReceived:
        return "view_received";
    case Event::viewApplied:
        return "view_applied";
    case Event::framePresented:
        return "frame_presented";
    case Event::playerUpdate:
        return "player_update";
    case Event::halfUpdate:
        return "half_update";
    case Event::s0:
        return "s0";
    case Event::mark:
        if (const auto* info = markInfo(r.mark))
            return info->name.data(); // literals: NUL-terminated
        return "mark";
    }
    return "unknown";
}
void field(std::string& out, const char* name, double value) {
    char text[64];
    std::snprintf(text, sizeof(text), ",\"%s\":%.10g", name, value);
    out += text;
}
void field(std::string& out, const char* name, std::uint64_t value) {
    char text[64];
    std::snprintf(text, sizeof(text), ",\"%s\":%llu", name, static_cast<unsigned long long>(value));
    out += text;
}
std::string quoted(const std::string& text) {
    std::string out = "\"";
    for (const char c : text) {
        if (c == '"' || c == '\\')
            out += '\\';
        if (static_cast<unsigned char>(c) >= 0x20)
            out += c;
    }
    return out + "\"";
}
int roleOf(const Record& r) {
    switch (r.event) {
    case Event::inputSampled:
        return r.slot == 0 ? 1 : 2;
    case Event::inputReceived:
    case Event::inputConsumed:
    case Event::viewPublished:
        return 1;
    case Event::inputSent:
    case Event::viewReceived:
    case Event::viewApplied:
        return 2;
    default:
        return 0;
    }
}
} // namespace

std::string format(const Record& r) {
    std::string out = std::string("{\"e\":\"") + eventName(r) + "\"";
    field(out, "t", static_cast<std::uint64_t>(r.time));
    switch (r.event) {
    case Event::inputSampled:
        field(out, "slot", std::uint64_t{r.slot});
        field(out, "seq", std::uint64_t{r.a});
        break;
    case Event::inputSent:
        field(out, "seq", std::uint64_t{r.a});
        break;
    case Event::inputReceived:
        field(out, "slot", std::uint64_t{r.slot});
        field(out, "seq", std::uint64_t{r.a});
        break;
    case Event::inputConsumed:
        field(out, "slot", std::uint64_t{r.slot});
        field(out, "seq", std::uint64_t{r.a});
        field(out, "tick", std::uint64_t{r.b});
        break;
    case Event::viewPublished:
        field(out, "slot", std::uint64_t{r.slot});
        [[fallthrough]];
    case Event::viewReceived:
    case Event::viewApplied:
        field(out, "view", std::uint64_t{r.a});
        field(out, "ack", std::uint64_t{r.b});
        break;
    case Event::framePresented:
        field(out, "frame", std::uint64_t{r.a});
        field(out, "view", std::uint64_t{r.b});
        field(out, "seq", std::uint64_t{r.c});
        break;
    case Event::playerUpdate:
    case Event::halfUpdate:
        field(out, "intercepted", std::uint64_t{r.a});
        break;
    case Event::s0:
        field(out, "player_update", r.v[0]);
        field(out, "player_update_intercepted", r.v[1]);
        field(out, "half_update", r.v[2]);
        field(out, "half_update_intercepted", r.v[3]);
        break;
    case Event::mark: {
        // frame = frames presented before this mark (screen marks belong to frame + 1),
        // tick = newest consumed logic tick (host), view = newest applied view (client).
        field(out, "frame", std::uint64_t{r.a});
        field(out, "tick", std::uint64_t{r.b});
        field(out, "view", std::uint64_t{r.c});
        field(out, "slot", std::uint64_t{r.slot});
        // Field names per mark: the catalogue in core/netfix/diag.h.
        if (const auto* info = markInfo(r.mark))
            for (std::size_t i = 0; i < info->fields.size(); ++i)
                if (*info->fields[i])
                    field(out, info->fields[i], r.v[i]);
        break;
    }
    }
    return out + "}";
}

TraceWriter::TraceWriter(Options value) : options(std::move(value)) {
    file.open(options.path, std::ios::binary | std::ios::trunc);
    worker = std::thread([this] { run(); });
}
TraceWriter::~TraceWriter() {
    close();
}

const char* TraceWriter::role() const {
    std::lock_guard lock(mutex);
    return roleValue == 1 ? "host" : roleValue == 2 ? "client" : "none";
}

TraceWriter::Totals TraceWriter::totals() const {
    std::lock_guard lock(mutex);
    return counts;
}

void TraceWriter::record(Record r) {
    r.time = options.clock ? options.clock() : 0;
    std::lock_guard lock(mutex);
    if (stopping)
        return;
    if (!roleValue)
        roleValue = roleOf(r);
    switch (r.event) {
    case Event::inputSampled:
        lastSampled = r.a;
        break;
    case Event::inputConsumed:
        lastTick = r.b;
        break;
    case Event::viewApplied:
        lastApplied = r.a;
        break;
    case Event::framePresented:
        r.a = ++frames;
        r.b = lastApplied;
        r.c = lastSampled;
        break;
    case Event::mark:
        r.a = frames;
        r.b = lastTick;
        r.c = lastApplied;
        break;
    case Event::playerUpdate:
    case Event::halfUpdate: {
        const auto base = r.event == Event::playerUpdate ? 0u : 2u;
        ++updates[base];
        updates[base + 1] += r.a;
        if (!secondStart)
            secondStart = r.time;
        if (r.time - secondStart < options.frequency)
            return;
        Record second{Event::s0};
        second.time = r.time;
        for (std::size_t i = 0; i < updates.size(); ++i)
            second.v[i] = updates[i];
        updates = {};
        secondStart = r.time;
        r = second;
        break;
    }
    default:
        break;
    }
    if (queue.size() + pending.size() >= options.maxQueued) {
        ++counts.dropped;
        return;
    }
    queue.push_back(r);
}

std::string TraceWriter::header() const {
    std::string out = "{\"netfix_trace\":1,\"build\":" + quoted(options.build) + ",\"role\":" +
                      quoted(roleValue == 1   ? "host"
                             : roleValue == 2 ? "client"
                                              : "none") +
                      ",\"clock\":" + quoted(options.clockName);
    field(out, "clock_frequency", static_cast<std::uint64_t>(options.frequency));
    field(out, "pid", std::uint64_t{options.pid});
    out += ",\"clock_scope\":\"one machine: times are comparable between processes on the same "
           "machine only\",\"switches\":" +
           quoted(options.switches) + "}";
    return out;
}

std::string TraceWriter::roleLine() const {
    return std::string("{\"e\":\"role\",\"role\":\"") +
           (roleValue == 1   ? "host"
            : roleValue == 2 ? "client"
                             : "none") +
           "\"}\n";
}

void TraceWriter::run() {
    std::vector<Record> batch;
    std::uint64_t bytes = 0;
    const auto started = std::chrono::steady_clock::now();
    while (true) {
        bool closing = false;
        std::string text;
        {
            std::unique_lock lock(mutex);
            wake.wait_for(lock, options.interval, [this] { return stopping; });
            if (exitFlushed)
                return; // flushAtExit wrote the rest
            batch.swap(queue);
            closing = stopping;
            // The header names the role; hold events back until an event has shown it, or until
            // the role timeout says that no session event is coming.
            const bool waiting = std::chrono::steady_clock::now() - started < options.roleTimeout;
            if (!headerWritten && !roleValue && !closing && waiting) {
                pending.insert(pending.end(), batch.begin(), batch.end());
                batch.clear();
                continue;
            }
            if (!headerWritten) {
                text = header() + '\n';
                headerWritten = true;
                headerRole = roleValue;
            } else if (roleValue != headerRole) {
                text = roleLine();
                headerRole = roleValue;
            }
            if (!pending.empty()) {
                pending.insert(pending.end(), batch.begin(), batch.end());
                batch.swap(pending);
                pending.clear();
            }
        }
        // Formatting and file output happen without the lock: producers never wait for the disk.
        std::uint64_t written = 0, dropped = 0;
        for (const auto& r : batch) {
            auto line = format(r) + '\n';
            if (bytes + text.size() + line.size() > options.maxBytes) {
                ++dropped;
                continue;
            }
            text += line;
            ++written;
        }
        batch.clear();
        if (file && !text.empty()) {
            file.write(text.data(), static_cast<std::streamsize>(text.size()));
            file.flush();
        }
        bytes += text.size();
        {
            std::lock_guard lock(mutex);
            counts.written += written;
            counts.dropped += dropped;
            counts.bytes = bytes;
        }
        if (closing)
            break;
    }
    std::string end = "{\"e\":\"end\"";
    {
        std::lock_guard lock(mutex);
        field(end, "written", counts.written);
        field(end, "dropped", counts.dropped);
    }
    end += "}\n";
    if (file) {
        file.write(end.data(), static_cast<std::streamsize>(end.size()));
        file.flush();
    }
}

void TraceWriter::close() {
    {
        std::lock_guard lock(mutex);
        if (closed && !exitFlushed)
            return;
        closed = stopping = true;
    }
    wake.notify_all();
    if (worker.joinable())
        worker.join();
    file.close();
}

void TraceWriter::flushAtExit() {
    // The process is ending and the system may already have stopped the writer thread, possibly
    // while it held the lock. Never wait: if the lock is taken, give up (the file keeps what was
    // written so far).
    std::unique_lock lock(mutex, std::try_to_lock);
    if (!lock.owns_lock() || closed)
        return;
    closed = stopping = exitFlushed = true;
    std::vector<Record> batch;
    batch.swap(pending);
    batch.insert(batch.end(), queue.begin(), queue.end());
    queue.clear();
    std::string text;
    if (!headerWritten) {
        text = header() + '\n';
        headerWritten = true;
        headerRole = roleValue;
    } else if (roleValue != headerRole) {
        text = roleLine();
        headerRole = roleValue;
    }
    for (const auto& r : batch) {
        auto line = format(r) + '\n';
        if (counts.bytes + text.size() + line.size() > options.maxBytes) {
            ++counts.dropped;
            continue;
        }
        text += line;
        ++counts.written;
    }
    counts.bytes += text.size();
    text += "{\"e\":\"end\"";
    field(text, "written", counts.written);
    field(text, "dropped", counts.dropped);
    text += ",\"at_exit\":true}\n";
    if (file) {
        file.write(text.data(), static_cast<std::streamsize>(text.size()));
        file.flush();
    }
}
} // namespace isaac::netfix::diag
