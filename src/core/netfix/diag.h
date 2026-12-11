#pragma once
#include <array>
#include <atomic>
#include <cstdint>
#include <string_view>

// netfix diagnostics: timing events for the lab (switch [features] diagnostics).
//
// Upstream files call these hooks at registered seams through NETFIX_DIAG(...). With the
// switch off no sink is installed and every seam costs one acquire load of `sink()` and one
// branch; the hook's arguments are not even evaluated. With the switch on the sink (the trace
// writer, core/netfix/trace.h) stamps each event with its clock and queues it; formatting and
// file output happen on the writer's own thread.
//
// Nothing here touches the wire: every event is keyed by numbers upstream already carries
// (the input sequence, the view's tick and its acknowledged input sequence) and logged locally
// on each side. The README of netfix lists the exact code point of every event.
namespace isaac::netfix::diag {
enum class Event : std::uint8_t {
    inputSampled,   // both: slot = own seat, a = input sequence
    inputSent,      // client: a = input sequence
    inputReceived,  // host: slot, a = input sequence
    inputConsumed,  // host: slot, a = input sequence, b = logic tick
    viewPublished,  // host: slot, a = view tick, b = acknowledged input sequence
    viewReceived,   // client: a = view tick, b = acknowledged input sequence
    viewApplied,    // client: a = view tick, b = acknowledged input sequence
    framePresented, // both: filled in by the sink (frame number, newest view and input)
    playerUpdate,   // both: a = 1 when the native update was intercepted (replica)
    halfUpdate,     // both: a = 1 when the native half-frame update was intercepted
    mark,           // Lua: mark = which mark, slot and v = its values
    s0,             // sink: per-second counts of playerUpdate and halfUpdate (v[0..3])
};
// Lua marks (native.netfix.trace(name, slot, v1..v8)). Append only; the catalogue below gives each
// mark its name and the field names of its values.
enum class Mark : std::uint8_t {
    damage = 1,
    screenPlayer,
    screenShot,
    spawn,
    hostShot,
    dodge,
    released,
    reportSent,
    reportReceived,
    reportVerdict,
    damageApplied,
    damageDetail,
    hitHidden,
    hitNotDrawn,
    verdictReceived,
    hitShown,
    hurtSeen,
    hurtLocal,
    sound,
    pad,
    inputSeen,
    moved,
    damageSource,
    scopeSkip,
    contactEpisode,
};
struct MarkInfo {
    Mark mark;
    std::string_view name;
    std::array<const char*, 8> fields; // "" = not printed
};
inline constexpr std::array<MarkInfo, 25> marks{{
    // damage: the host's damage callback (source = the source entity's host identity).
    {Mark::damage, "damage", {"source", "source_type", "px", "py", "psize", "sx", "sy", "ssize"}},
    // where: the Lua callback the position was read in (0 MC_POST_RENDER, 1 the entity's own
    // render callback, i.e. while the engine draws it).
    {Mark::screenPlayer, "screen_player", {"x", "y", "size", "where", "", "", "", ""}},
    {Mark::screenShot, "screen_shot", {"id", "x", "y", "size", "where", "", "", ""}},
    // spawn: a scripted shot; F also records the host copy's and the drawn offset from home and
    // the age of the drawn report when it was fired.
    {Mark::spawn, "spawn", {"id", "x", "y", "vx", "vy", "copy_dy", "drawn_dy", "drawn_age_ms"}},
    {Mark::hostShot, "host_shot", {"id", "sx", "sy", "ssize", "px", "py", "psize", ""}},
    // dodge: a scripted dodge started (id of the shot, its T window and time to contact in ms,
    // direction, the dodger's drawn position and the shot's drawn position).
    {Mark::dodge, "dodge", {"id", "window_ms", "ttc_ms", "dir", "x", "y", "sx", "sy"}},
    // released: the dodge input ended (reason 1 off course on screen, 2 depth limit, 3 shot gone).
    {Mark::released, "released", {"id", "reason", "x", "y", "sx", "sy", "", ""}},
    // victim_hits: the guest saw contact and sent a report (newest sampled input sequence, both
    // drawn positions, the drawn clearance).
    {Mark::reportSent, "report_sent", {"id", "seq", "px", "py", "sx", "sy", "clearance", ""}},
    {Mark::reportReceived, "report_received", {"id", "seq", "px", "py", "sx", "sy", "", ""}},
    // verdict: accepted 1/0, reason code (netfix/README.md), host-side distance at the reported
    // input, logic frames since the projectile was last seen, the bound used, 1 when the
    // projectile no longer existed (its stored record was used).
    {Mark::reportVerdict,
     "report_verdict",
     {"id", "accepted", "reason", "distance", "frames", "bound", "gone", ""}},
    {Mark::damageApplied,
     "damage_applied",
     {"id", "amount", "flags", "px", "py", "sx", "sy", "gone"}},
    // detail of one applied damage: TakeDamage's return value (1/0), the player's damage cooldown
    // and hearts (red + soul + black, half hearts) before and after the call, the countdown passed
    // and the source kind (1 the live projectile, 0 none: the projectile was gone).
    {Mark::damageDetail,
     "damage_detail",
     {"id", "returned", "cooldown_before", "cooldown_after", "hearts_before", "hearts_after",
      "countdown", "source"}},
    // victim_hits v2 on the guest: the replica was hidden at its report (render frame count of
    // the module); the first later frame drawn without it (ms since the report; state 0 hidden,
    // 1 already removed, 2 visible again); the host's verdict arrived (ms since the report, 1 when
    // the replica had already been shown again); the replica was shown again (reason 1 rejected,
    // 2 no verdict in time).
    {Mark::hitHidden, "hit_hidden", {"id", "render_frame", "", "", "", "", "", ""}},
    {Mark::hitNotDrawn, "hit_not_drawn", {"id", "after_ms", "state", "", "", "", "", ""}},
    {Mark::verdictReceived,
     "verdict_received",
     {"id", "accepted", "reason", "after_ms", "shown", "", "", ""}},
    {Mark::hitShown, "hit_shown", {"id", "reason", "after_ms", "", "", "", "", ""}},
    // lab: the guest's own player first shows a hurt state from the host (hearts, soul hearts,
    // damage cooldown, 1 when its sprite plays "Hit", hearts at the previous frame).
    {Mark::hurtSeen,
     "hurt_seen",
     {"hearts", "soul", "cooldown", "hit_anim", "hearts_before", "", "", ""}},
    // victim_hits v3 / victim_contact on the guest, local hurt presentation: event 1 started,
    // 2 ended, 3 not started, 4 a verdict did not stop it, 5 a report joined the running one;
    // reason (end: 1 ran its course, 2 rejected, 3 accepted without damage, 4 no verdict and no
    // hurt from the host in time; not started: 1 invincibility running, 2 Holy Mantle up; not
    // stopped: 2 rejected / 3 accepted without damage while the host's own hurt already ran,
    // 6 out of scope, waiting for the host's native hurt, 7 another joined report is pending or
    // took damage); the host's damage cooldown in the view; render frames since the start; ms
    // since the report.
    {Mark::hurtLocal,
     "hurt_local",
     {"id", "event", "reason", "host_cooldown", "frames", "after_ms", "", ""}},
    // a one-shot sound on the guest: its id, 1 played locally / 0 from the host's view, 1 when the
    // host's event was suppressed (already played locally), ms since the local hurt started.
    {Mark::sound, "sound", {"sound", "local", "suppressed", "after_ms", "", "", "", ""}},
    // lab, input chain of one player: the scenario set the virtual pad (buttons); a player update
    // saw the action (pressed 1/0, logic frame, 1 when it was a half-frame update); the player's
    // position changed (where 0 player update, 1 its render).
    {Mark::pad, "pad", {"buttons", "", "", "", "", "", "", ""}},
    {Mark::inputSeen, "input_seen", {"pressed", "logic_frame", "half", "vx", "vy", "", "", ""}},
    {Mark::moved, "moved", {"x", "y", "where", "logic_frame", "", "", "", ""}},
    // lab census: one damage a player took (seat in slot): amount, damage flags, source entity
    // type, variant, subtype, projectile flags (low 32 bits), spawner type, 1 when the source
    // entity was gone (no entity).
    {Mark::damageSource,
     "damage_source",
     {"amount", "flags", "type", "variant", "subtype", "pflags", "spawner", "no_entity"}},
    // victim_hits v4 on the guest: its screen showed a contact with a projectile the host had
    // announced out of scope; not reported (decided natively). Once per projectile.
    {Mark::scopeSkip, "scope_skip", {"id", "clearance", "", "", "", "", "", ""}},
    // victim_contact on the host: one contact episode of cancelled native damage for a guest's
    // player (slot) and an enemy: whether a report from that slot for that enemy came within 30
    // logic frames, the enemy's type and variant, the host's own clearance between that enemy and
    // that player (minimum over the episode's cancelled calls), the number of cancelled calls, the
    // logic frames it lasted and the host's clearance at its first call.
    {Mark::contactEpisode,
     "contact_episode",
     {"id", "matched", "type", "variant", "min_clearance", "calls", "frames", "first_clearance"}},
}};
inline const MarkInfo* findMark(std::string_view name) {
    for (const auto& info : marks)
        if (info.name == name)
            return &info;
    return nullptr;
}
inline const MarkInfo* markInfo(Mark mark) {
    for (const auto& info : marks)
        if (info.mark == mark)
            return &info;
    return nullptr;
}

struct Record {
    Event event{};
    Mark mark{};
    std::uint8_t slot = 0;
    std::uint32_t a = 0, b = 0, c = 0;
    std::int64_t time = 0; // set by the sink
    std::array<double, 8> v{};
};

class Sink {
  public:
    virtual ~Sink() = default;
    virtual void record(Record record) = 0;
};

inline std::atomic<Sink*>& sink() {
    static std::atomic<Sink*> value{nullptr};
    return value;
}
inline bool active() {
    return sink().load(std::memory_order_acquire) != nullptr;
}
inline void emit(const Record& record) {
    if (auto* target = sink().load(std::memory_order_acquire))
        target->record(record);
}

inline void inputSampled(unsigned slot, std::uint32_t sequence) {
    emit({Event::inputSampled, {}, static_cast<std::uint8_t>(slot), sequence});
}
inline void inputSent(std::uint32_t sequence) {
    emit({Event::inputSent, {}, 0, sequence});
}
inline void inputReceived(unsigned slot, std::uint32_t sequence) {
    emit({Event::inputReceived, {}, static_cast<std::uint8_t>(slot), sequence});
}
// One record per remote seat (slots 1..players-1): the input the logic tick consumes.
template <class Sequences>
inline void inputConsumed(std::uint32_t tick, unsigned players, const Sequences& sequences) {
    for (unsigned slot = 1; slot < players && slot < sequences.size(); ++slot)
        emit({Event::inputConsumed, {}, static_cast<std::uint8_t>(slot), sequences[slot], tick});
}
inline void viewPublished(unsigned slot, std::uint32_t tick, std::uint32_t acknowledged) {
    emit({Event::viewPublished, {}, static_cast<std::uint8_t>(slot), tick, acknowledged});
}
inline void viewReceived(std::uint32_t tick, std::uint32_t acknowledged) {
    emit({Event::viewReceived, {}, 0, tick, acknowledged});
}
inline void viewApplied(std::uint32_t tick, std::uint32_t acknowledged) {
    emit({Event::viewApplied, {}, 0, tick, acknowledged});
}
inline void framePresented() {
    emit({Event::framePresented});
}
inline void playerUpdate(bool intercepted) {
    emit({Event::playerUpdate, {}, 0, intercepted ? 1u : 0u});
}
inline void halfUpdate(bool intercepted) {
    emit({Event::halfUpdate, {}, 0, intercepted ? 1u : 0u});
}
} // namespace isaac::netfix::diag

// The only form used at upstream seams: the call (and its arguments) runs only with a sink.
#define NETFIX_DIAG(call)                                                                          \
    do {                                                                                           \
        if (::isaac::netfix::diag::active())                                                       \
            ::isaac::netfix::diag::call;                                                           \
    } while (0)
