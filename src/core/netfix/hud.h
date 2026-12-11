#pragma once
#include <atomic>
#include <cstdint>
#include <optional>

// The engine HUD's parts a mode hides or moves on this end (outer docs/tft U5, native part 2a):
// portable decisions only, no game memory. The native side is src/netfix/hud (Repentance+); every
// setting is local display, nothing goes on the wire, and with no call from Lua nothing changes.
namespace isaac::netfix::hud {
// Local display flags (native.netfix.hud_hide): while set, the engine's stat column (StatHUD) /
// the item history column on the right (HistoryHUD) registers no player on this end, so it draws
// nothing; the player's Options (FoundHUD, ExtraHUDStyle) are never touched. Read by seams S142
// and S143 (the version archive's common frontend_hud.cpp). Main thread only.
inline std::atomic<bool>& statsHidden() {
    static std::atomic<bool> hidden{false};
    return hidden;
}
inline std::atomic<bool>& itemsHidden() {
    static std::atomic<bool> hidden{false};
    return hidden;
}

// One flag's applied state: the engine object is reset once on each change (StatHUD::Reset,
// HistoryHUD::Clear), not every frame. step() returns the new value when it differs from the
// applied one; the caller resets the object and calls applied(). While there is no HUD (no game)
// nothing is applied, so the change is made on the first call that has one.
struct Toggle {
    bool current = false;
    std::optional<bool> step(bool wanted) const {
        return wanted != current ? std::optional<bool>(wanted) : std::nullopt;
    }
    void applied(bool value) {
        current = value;
    }
};

// The expiry of the mode's HUD settings (U5 2b): a mode calls the setters every rendered frame;
// when it stops (a Lua error, the mode gone without saying so) the engine's HUD comes back by
// itself after staleFrames rendered frames without a call. renew() on every setter call, tick()
// once per rendered frame (the HUD's last call, HUD::RenderBossBar): true exactly once, on the
// frame the settings go stale; the caller then gives everything back.
inline constexpr int staleFrames = 30; // half a second at 60 rendered frames per second
struct Lease {
    int idle = -1; // rendered frames since the last call; -1: nothing to give back
    void renew() {
        idle = 0;
    }
    bool tick() {
        if (idle < 0)
            return false;
        if (++idle <= staleFrames)
            return false;
        idle = -1;
        return true;
    }
    bool active() const {
        return idle >= 0;
    }
};

// The boss health bar's lift (native.netfix.hud_boss_dy): pixels added to the bar's y while it is
// forced to the bottom of the screen; negative is up. 0 leaves the bar to the engine (top or bottom
// as the player's BossHpOnBottom and the boss say). Anything else, NaN included, is clamped here.
inline constexpr float bossLiftMin = -80.0f, bossLiftMax = 0.0f;
inline float bossLift(double wanted) {
    if (!(wanted >= bossLiftMin))
        return wanted < bossLiftMin ? bossLiftMin : 0.0f;
    return wanted > bossLiftMax ? bossLiftMax : static_cast<float>(wanted);
}
} // namespace isaac::netfix::hud
