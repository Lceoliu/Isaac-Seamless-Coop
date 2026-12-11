#pragma once
#include "core/latest_mailbox.h"
#include "core/spsc_queue.h"
#include "core/netfix/features.h"
#include "net/netfix/caps.h"
#include "net/netfix/kinds.h"
#include "net/netfix/wire.h"
#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <cstdint>
#include <deque>
#include <optional>
#include <span>
#include <string_view>
#include <vector>

struct _ENetPeer;

// One netfix link per upstream connection (a member of ConnectionPipe). The
// main thread sends and takes messages; the network thread moves them to and
// from ENet in the two hooks below. The network thread never calls Lua.
//
// Delivery contract:
//   * unreliable: per kind only the newest message is kept, in both directions;
//     ordering across kinds is not guaranteed and a late datagram can be dropped.
//   * reliable: ordered, bounded queues; a full queue drops and counts.
//   * every message belongs to one generation fence; a message whose fence no
//     longer matches is dropped and counted, never delivered.
//   * a guest only talks to the host, as in upstream.
// Nothing throws: every limit drops the message and increments a counter.
namespace isaac::netfix {
using Clock = std::chrono::steady_clock;

struct Frame {
    std::uint8_t kind = 0;
    bool reliable = false;
    std::uint32_t fence = 0;
    std::uint32_t sequence = 0; // Per kind, for counting superseded unreliable frames.
    std::vector<std::uint8_t> payload;
};

struct Quota {
    double messagesPerSecond, messageBurst, bytesPerSecond, byteBurst;
};
inline constexpr Quota unreliableQuota{240, 16, 64 * 1024, 16 * 1024},
    reliableQuota{64, 32, 32 * 1024, 16 * 1024};
inline constexpr double receiveSlack = 2; // Bursts may bunch up on the way.

class RateLimit {
    struct Bucket {
        double rate, burst, tokens;
        bool take(double amount) {
            if (tokens < amount)
                return false;
            tokens -= amount;
            return true;
        }
        void refill(double seconds) {
            tokens = std::min(burst, tokens + seconds * rate);
        }
    };
    Bucket messages, bytes;
    std::optional<Clock::time_point> at;

  public:
    explicit RateLimit(Quota quota, double slack = 1)
        : messages{quota.messagesPerSecond, quota.messageBurst * slack, quota.messageBurst * slack},
          bytes{quota.bytesPerSecond, quota.byteBurst * slack, quota.byteBurst * slack} {}
    bool admit(Clock::time_point now, std::size_t size) {
        if (at && now > *at) {
            const auto seconds = std::chrono::duration<double>(now - *at).count();
            messages.refill(seconds);
            bytes.refill(seconds);
        }
        at = now;
        if (messages.tokens < 1 || bytes.tokens < static_cast<double>(size))
            return false;
        messages.take(1);
        bytes.take(static_cast<double>(size));
        return true;
    }
};

#define NETFIX_COUNTERS(X)                                                                         \
    X(sentUnreliable)                                                                              \
    X(sentReliable)                                                                                \
    X(receivedUnreliable)                                                                          \
    X(receivedReliable)                                                                            \
    X(rejectedInactive)                                                                            \
    X(rejectedKind)                                                                                \
    X(rejectedSize)                                                                                \
    X(rejectedRate)                                                                                \
    X(rejectedQueue)                                                                               \
    X(rejectedExperimental)                                                                        \
    X(supersededOut)                                                                               \
    X(supersededIn)                                                                                \
    X(sendFailed)                                                                                  \
    X(droppedDisabled)                                                                             \
    X(droppedEarly)                                                                                \
    X(droppedMalformed)                                                                            \
    X(droppedVersion)                                                                              \
    X(droppedKind)                                                                                 \
    X(droppedChannel)                                                                              \
    X(droppedRate)                                                                                 \
    X(droppedQueue)                                                                                \
    X(droppedFence)                                                                                \
    X(heldFence)

struct CounterValues {
#define NETFIX_FIELD(name) std::uint64_t name = 0;
    NETFIX_COUNTERS(NETFIX_FIELD)
#undef NETFIX_FIELD
    template <class F> void each(F visit) const {
#define NETFIX_VISIT(name) visit(#name, name);
        NETFIX_COUNTERS(NETFIX_VISIT)
#undef NETFIX_VISIT
    }
};

enum class SendResult {
    queued,
    inactive,
    badSlot,
    badKind,
    tooLarge,
    rateLimited,
    queueFull,
    experimentalOff, // Script send of an experimental kind while experimental_kinds is off.
};
std::string_view name(SendResult);

// The network-thread side writes ENet packets through this interface.
struct Sink {
    virtual ~Sink() = default;
    virtual bool send(std::uint8_t channel, std::span<const std::uint8_t> bytes, bool reliable) = 0;
};

class Link {
  public:
    static constexpr std::size_t outgoingReliable = 32, incomingReliable = 64, heldLimit = 16;

    // Main thread.
    SendResult send(std::uint8_t kind, std::span<const std::uint8_t> payload, bool reliable,
                    Clock::time_point now);
    std::optional<Frame> take();
    // Counts a script send refused before it reached this link (see netfix::scriptSend).
    void refuseExperimental() {
        count(stats.rejectedExperimental);
    }
    CounterValues counters() const;
    bool active() const {
        return activeFlag.load(std::memory_order_acquire);
    }
    // True once per connection, when the peer's capability list has arrived (the run-log line
    // netfix_caps, netfix::logNegotiated).
    bool takeNegotiated() {
        return peerHeard.load(std::memory_order_acquire) && !negotiatedTaken.exchange(true);
    }
    // The peer's capability list, once negotiated on this connection.
    std::optional<FeatureMask> peerFeatures() const {
        if (!peerHeard.load(std::memory_order_acquire))
            return {};
        return peerMask.load(std::memory_order_acquire);
    }

    // Network thread. `receive` returns true when the datagram belonged to
    // netfix (it is then consumed even if dropped); upstream handles the rest.
    bool receive(std::span<const std::uint8_t> packet, std::uint8_t channel, bool compatible,
                 bool authority, std::uint32_t fence, Clock::time_point now);
    void service(bool authority, std::uint32_t fence, bool closing, Clock::time_point now,
                 Sink& sink);

  private:
    struct Counters {
#define NETFIX_ATOMIC(name) std::atomic<std::uint64_t> name{0};
        NETFIX_COUNTERS(NETFIX_ATOMIC)
#undef NETFIX_ATOMIC
    };
    struct LatestLane {
        std::array<LatestMailbox<Frame>, 256> slots;
        std::array<std::atomic<std::uint64_t>, 4> dirty{};
        void publish(Frame frame) {
            const auto kind = frame.kind;
            slots[kind].publish(std::make_unique<Frame>(std::move(frame)));
            dirty[kind / 64].fetch_or(std::uint64_t{1} << (kind % 64), std::memory_order_acq_rel);
        }
        // Takes one waiting frame (lowest kind first).
        std::unique_ptr<Frame> take();
        std::size_t clear();
    };
    static void count(std::atomic<std::uint64_t>& counter, std::uint64_t amount = 1) {
        counter.fetch_add(amount, std::memory_order_relaxed);
    }
    void begin(bool authority);
    void changeFence(std::uint32_t fence);
    void deliver(Frame frame);
    bool emit(Sink& sink, const Frame& frame, std::uint32_t fence);

    Counters stats;
    std::atomic<bool> activeFlag{false}, peerHeard{false}, negotiatedTaken{false};
    std::atomic<FeatureMask> peerMask{0};
    std::atomic<std::uint32_t> currentFence{0};
    // Main thread -> network thread.
    SpscQueue<Frame, outgoingReliable> outgoing;
    LatestLane outgoingLatest;
    std::array<std::uint32_t, 256> producedSequence{}; // Main thread.
    std::array<std::uint32_t, 256> emittedSequence{};  // Network thread.
    RateLimit sendReliable{reliableQuota}, sendUnreliable{unreliableQuota};
    // Network thread -> main thread.
    SpscQueue<Frame, incomingReliable> incoming;
    LatestLane incomingLatest;
    std::array<std::uint32_t, 256> arrivedSequence{}; // Network thread.
    std::array<std::uint32_t, 256> takenSequence{};   // Main thread.
    // Network thread only.
    bool begun = false, enabled = false;
    std::uint32_t fence = 0;
    std::deque<Frame> held; // Reliable frames that overtook their generation fence.
    caps::Negotiation negotiation;
    RateLimit receiveReliable{reliableQuota, receiveSlack},
        receiveUnreliable{unreliableQuota, receiveSlack};
};

// ENet glue for the upstream transport (src/net/udp_io.cpp, seams S05 and S06).
bool receive(Link& link, std::span<const std::uint8_t> packet, std::uint8_t channel,
             bool compatible, bool authority, std::uint32_t fence);
void service(Link& link, _ENetPeer* peer, bool authority, std::uint32_t fence, bool closing);
} // namespace isaac::netfix
