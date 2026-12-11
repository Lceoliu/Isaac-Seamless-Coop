#pragma once
// netfix switch `host_half_input` (local only, nothing on the wire; outer
// docs/DESIGN_FEEL.md 2.14).
//
// The host samples its own controls once per simulation step (runtime/session.cpp
// captureNextInput) and the native half-frame update between two steps reuses that accepted
// frame, so the host's own player reacts up to one logic frame later than in a solo game, where
// the half update reads the controller again. With the switch on, the half update of a running
// session on the host reads the host's current held controls for its own seat, through the same
// presentation-input path a guest's prediction uses (input::PresentationInputScope). Button edges
// ("triggered") are left out: they stay latched for the next simulation step, so nothing that acts
// once per press can happen twice. Other seats and the simulation step itself are unchanged.
//
// Used at seam S31 (engine/versions/common/bootstrap.cpp, updateHalfFrames). Switch off, a guest,
// or no running session: nothing happens.
//
// Header-only on purpose: upstream's bootstrap tests link bootstrap.cpp without the engine, so the
// seam must not add a link dependency. src/netfix/host_half_input.cpp installs the hook when it is
// linked (the probe DLL); without it the object does nothing.
namespace isaac::netfix {
// begin(slot) returns true when it took over the half update's input for that slot; end() undoes
// it.
struct HostHalfInputHook {
    bool (*begin)(int slot);
    void (*end)();
};
inline const HostHalfInputHook* hostHalfInputHook = nullptr;

class HostHalfInput {
    bool active = false;

  public:
    // slot: this end's view slot (runtime::localViewSlot()).
    explicit HostHalfInput(int slot) {
        if (hostHalfInputHook)
            active = hostHalfInputHook->begin(slot);
    }
    ~HostHalfInput() {
        if (active)
            hostHalfInputHook->end();
    }
    HostHalfInput(const HostHalfInput&) = delete;
    HostHalfInput& operator=(const HostHalfInput&) = delete;
};
} // namespace isaac::netfix
