#include "net/netfix/link.h"
#include <bit>

namespace isaac::netfix {
std::string_view name(SendResult result) {
    switch (result) {
    case SendResult::queued:
        return "queued";
    case SendResult::inactive:
        return "inactive";
    case SendResult::badSlot:
        return "bad_slot";
    case SendResult::badKind:
        return "bad_kind";
    case SendResult::tooLarge:
        return "too_large";
    case SendResult::rateLimited:
        return "rate_limited";
    case SendResult::queueFull:
        return "queue_full";
    case SendResult::experimentalOff:
        return "experimental_off";
    }
    return "unknown";
}

std::unique_ptr<Frame> Link::LatestLane::take() {
    for (unsigned word = 0; word < dirty.size(); ++word) {
        auto bits = dirty[word].load(std::memory_order_acquire);
        while (bits) {
            const auto index = static_cast<unsigned>(std::countr_zero(bits));
            const auto mask = std::uint64_t{1} << index;
            bits &= ~mask;
            dirty[word].fetch_and(~mask, std::memory_order_acq_rel);
            if (auto frame = slots[word * 64 + index].take())
                return frame;
        }
    }
    return nullptr;
}
std::size_t Link::LatestLane::clear() {
    for (auto& word : dirty)
        word.store(0, std::memory_order_release);
    std::size_t cleared = 0;
    for (auto& slot : slots)
        cleared += slot.take() != nullptr;
    return cleared;
}

SendResult Link::send(std::uint8_t kind, std::span<const std::uint8_t> payload, bool reliable,
                      Clock::time_point now) {
    SendResult result = SendResult::queued;
    if (!active())
        result = SendResult::inactive;
    else if (!kinds::scriptMaySend(kind, reliable))
        result = SendResult::badKind;
    else if (payload.size() > wire::maxPayload(reliable))
        result = SendResult::tooLarge;
    else if (!(reliable ? sendReliable : sendUnreliable).admit(now, payload.size()))
        result = SendResult::rateLimited;
    else {
        Frame frame{kind, reliable, 0, ++producedSequence[kind], {payload.begin(), payload.end()}};
        if (!reliable)
            outgoingLatest.publish(std::move(frame));
        else if (!outgoing.push(std::move(frame)))
            result = SendResult::queueFull;
    }
    switch (result) {
    case SendResult::queued:
    case SendResult::badSlot:
        break;
    case SendResult::inactive:
        count(stats.rejectedInactive);
        break;
    case SendResult::badKind:
        count(stats.rejectedKind);
        break;
    case SendResult::tooLarge:
        count(stats.rejectedSize);
        break;
    case SendResult::rateLimited:
        count(stats.rejectedRate);
        break;
    case SendResult::queueFull:
        count(stats.rejectedQueue);
        break;
    case SendResult::experimentalOff: // Decided before the link (scriptSend); not produced here.
        count(stats.rejectedExperimental);
        break;
    }
    return result;
}

std::optional<Frame> Link::take() {
    const auto expected = currentFence.load(std::memory_order_acquire);
    while (auto frame = incoming.pop()) {
        if (frame->fence == expected)
            return frame;
        count(stats.droppedFence);
    }
    while (auto frame = incomingLatest.take()) {
        auto& last = takenSequence[frame->kind];
        if (frame->sequence > last + 1)
            count(stats.supersededIn, frame->sequence - last - 1);
        last = frame->sequence;
        if (frame->fence == expected)
            return std::move(*frame);
        count(stats.droppedFence);
    }
    return {};
}

CounterValues Link::counters() const {
    CounterValues values;
#define NETFIX_LOAD(name) values.name = stats.name.load(std::memory_order_relaxed);
    NETFIX_COUNTERS(NETFIX_LOAD)
#undef NETFIX_LOAD
    return values;
}

void Link::begin(bool authority) {
    if (begun)
        return;
    begun = true;
    enabled = switches().enabled(Feature::channel);
    if (enabled)
        negotiation.start(authority ? caps::Role::host : caps::Role::guest,
                          announced(switches().enabled()));
}

void Link::changeFence(std::uint32_t next) {
    fence = next;
    currentFence.store(next, std::memory_order_release);
    // Superseded counters account for the unreliable frames cleared here.
    incomingLatest.clear();
    outgoingLatest.clear();
    negotiation.fenceChanged();
    std::deque<Frame> waiting;
    waiting.swap(held);
    for (auto& frame : waiting) {
        if (frame.fence == next)
            deliver(std::move(frame));
        else if (frame.fence > next)
            held.push_back(std::move(frame));
        else
            count(stats.droppedFence);
    }
}

void Link::deliver(Frame frame) {
    if (frame.kind == kinds::caps) {
        const auto list = caps::decode(frame.payload);
        if (!list || !negotiation.receive(*list)) {
            count(stats.droppedMalformed);
            return;
        }
        count(stats.receivedReliable);
        peerMask.store(list->mask, std::memory_order_release);
        peerHeard.store(true, std::memory_order_release);
        activeFlag.store((list->mask & bit(Feature::channel)) != 0, std::memory_order_release);
        return;
    }
    if (!frame.reliable) {
        frame.sequence = ++arrivedSequence[frame.kind];
        incomingLatest.publish(std::move(frame));
        count(stats.receivedUnreliable);
    } else if (incoming.push(std::move(frame)))
        count(stats.receivedReliable);
    else
        count(stats.droppedQueue);
}

bool Link::receive(std::span<const std::uint8_t> packet, std::uint8_t channel, bool compatible,
                   bool authority, std::uint32_t upstreamFence, Clock::time_point now) {
    if (!wire::ours(channel)) {
        // An upstream generation fence invalidates our realtime frames at once,
        // as upstream does for its own (see the fence branch in udp_io.cpp).
        if (enabled && !authority && channel == lan::datagram::reliableChannel &&
            packet.size() == 5 &&
            packet[0] == static_cast<std::uint8_t>(lan::datagram::Envelope::fence)) {
            std::uint32_t next = 0;
            for (std::size_t i = 1; i < 5; ++i)
                next = (next << 8) | packet[i];
            if (next > fence)
                changeFence(next);
        }
        return false;
    }
    if (!compatible) {
        count(stats.droppedEarly);
        return true;
    }
    begin(authority);
    if (!enabled) {
        count(stats.droppedDisabled);
        return true;
    }
    if (upstreamFence != fence)
        changeFence(upstreamFence);
    const bool reliable = channel == wire::reliableChannel;
    const auto decoded = wire::decode(packet, reliable);
    if (decoded.error != wire::Error::none) {
        count(decoded.error == wire::Error::version ? stats.droppedVersion
                                                    : stats.droppedMalformed);
        return true;
    }
    if (!kinds::accepted(decoded.kind, reliable)) {
        count(kinds::find(decoded.kind) || kinds::experimental(decoded.kind) ? stats.droppedChannel
                                                                             : stats.droppedKind);
        return true;
    }
    if (!(reliable ? receiveReliable : receiveUnreliable).admit(now, decoded.payload.size())) {
        count(stats.droppedRate);
        return true;
    }
    Frame frame{
        decoded.kind, reliable, decoded.fence, 0, {decoded.payload.begin(), decoded.payload.end()}};
    if (frame.fence == fence)
        deliver(std::move(frame));
    else if (!reliable || authority || frame.fence < fence)
        count(stats.droppedFence);
    else if (held.size() >= heldLimit)
        count(stats.droppedQueue);
    else {
        // A reliable frame can overtake the fence on another ENet channel.
        held.push_back(std::move(frame));
        count(stats.heldFence);
    }
    return true;
}

bool Link::emit(Sink& sink, const Frame& frame, std::uint32_t generation) {
    const auto bytes = wire::encode(generation, frame.kind, frame.payload);
    if (!sink.send(frame.reliable ? wire::reliableChannel : wire::unreliableChannel, bytes,
                   frame.reliable)) {
        count(stats.sendFailed);
        return false;
    }
    count(frame.reliable ? stats.sentReliable : stats.sentUnreliable);
    return true;
}

void Link::service(bool authority, std::uint32_t upstreamFence, bool closing, Clock::time_point now,
                   Sink& sink) {
    begin(authority);
    if (!enabled)
        return;
    if (upstreamFence != fence)
        changeFence(upstreamFence);
    if (closing)
        return;
    if (auto list = negotiation.poll(now))
        emit(sink, {kinds::caps, true, fence, 0, std::move(*list)}, fence);
    while (auto frame = outgoing.pop())
        emit(sink, *frame, fence);
    while (auto frame = outgoingLatest.take()) {
        auto& last = emittedSequence[frame->kind];
        if (frame->sequence > last + 1)
            count(stats.supersededOut, frame->sequence - last - 1);
        last = frame->sequence;
        emit(sink, *frame, fence);
    }
}
} // namespace isaac::netfix
