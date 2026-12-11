#pragma once
#include "core/input_actions.h"
#include "core/netfix/features.h"
#include "net/protocol.h"
#include <algorithm>
#include <charconv>
#include <cstdint>
#include <cstdlib>
#include <string_view>

// Portable host runtime & headless performance policies (netfix switches `fast_publish`,
// `dedicated_host`, and `dedicated_isolation`).
//
// With all switches off, every decision returns upstream's behaviour so zero behaviour changes.
namespace isaac::netfix::host_perf {

// Public dedicated TFT host pause protection (runtime/session.cpp): a single guest pressing Esc in
// a 7-player server must not pause everyone. Active only when both `dedicated_host` and
// `dedicated_isolation` are enabled and `slot > 0`.
inline bool suppressGuestPause(unsigned slot) {
    return slot > 0 && switches().enabled(Feature::dedicatedHost) &&
           switches().enabled(Feature::dedicatedIsolation);
}

// Clears menuPause on a suppressed guest slot and returns true if `command` must be ignored
// (`Command::pause`, or `Command::resume` from a non-owner).
inline bool filterGuestPause(unsigned slot, lan::Command command, unsigned menuOwner,
                             lan::InputFrame& input) {
    if (!suppressGuestPause(slot))
        return false;
    input.triggered &= ~(1u << input::action::menuPause);
    input.values[input::action::menuPause] = 0;
    return command == lan::Command::pause || (command == lan::Command::resume && slot != menuOwner);
}

// Headless UI overlay skipping (frontend.cpp): during a running session on a dedicated host with
// `fast_publish` enabled, skip ImGui draw(), renderNativeMenu(), and renderChat() to save llvmpipe
// CPU while keeping lobby/menu UI active when not in a running session.
inline bool skipHeadlessUi(bool runningSession) {
    return runningSession && switches().enabled(Feature::dedicatedHost) &&
           switches().enabled(Feature::fastPublish);
}

// Tier C GL null opt-in (frontend.cpp + netfix/headless_gl.cpp): reads `NETFIX_HEADLESS_NULL_GL`
// ("1" or "true" enables) and applies only when skipHeadlessUi(runningSession) is true.
inline bool parseNullGl(const char* raw) {
    if (!raw)
        return false;
    std::string_view text(raw);
    while (!text.empty() && (text.front() == ' ' || text.front() == '\t'))
        text.remove_prefix(1);
    while (!text.empty() && (text.back() == ' ' || text.back() == '\t'))
        text.remove_suffix(1);
    return text == "1" || text == "true";
}

inline bool nullGl(bool runningSession, bool visualCapture) {
    return !visualCapture && skipHeadlessUi(runningSession) &&
           parseNullGl(std::getenv("NETFIX_HEADLESS_NULL_GL"));
}

// Headless SwapBuffers pacer (frontend.cpp): reads `NETFIX_HEADLESS_RENDER_SKIP` (0 = disabled;
// N > 0 skips N originalSwap() calls between each presented swap, presenting 1 out of every N + 1
// frames). Only active when skipHeadlessUi(runningSession) is true (`dedicated_host` +
// `fast_publish` + running session) and lab visual capture is inactive. frontend.cpp::poll() always
// runs before shouldSkipSwap() so network polling never stalls, and Game::Update 30 Hz cadence
// remains driven by the engine's fixed-step loop (with VSync=0 on headless displays).
class HeadlessRenderPacer {
    unsigned skip_ = 0;
    std::uint64_t frame_ = 0;

  public:
    explicit HeadlessRenderPacer(unsigned skip = 0) : skip_(skip) {}

    static unsigned parseSkip(const char* raw) {
        if (!raw)
            return 0;
        std::string_view text(raw);
        while (!text.empty() && (text.front() == ' ' || text.front() == '\t'))
            text.remove_prefix(1);
        while (!text.empty() && (text.back() == ' ' || text.back() == '\t'))
            text.remove_suffix(1);
        if (text.empty())
            return 0;
        unsigned value = 0;
        const auto [ptr, ec] = std::from_chars(text.data(), text.data() + text.size(), value);
        if (ec != std::errc{} || ptr != text.data() + text.size())
            return 0;
        return value;
    }

    static unsigned sceneSkip(const char* authorityOnly, const char* interval) {
        // Keep a periodic presentation pulse for native render-owned resources.
        return parseNullGl(authorityOnly) ? 59u : std::min(9u, parseSkip(interval));
    }

    static HeadlessRenderPacer fromEnv() {
        return HeadlessRenderPacer(parseSkip(std::getenv("NETFIX_HEADLESS_RENDER_SKIP")));
    }

    unsigned skipCount() const {
        return skip_;
    }

    void reset() {
        frame_ = 0;
    }

    bool shouldSkipSwap(bool runningSession, bool labCaptureActive = false) {
        if (labCaptureActive || !skipHeadlessUi(runningSession) || skip_ == 0) {
            frame_ = 0;
            return false;
        }
        const bool skip = (frame_ % (static_cast<std::uint64_t>(skip_) + 1)) != 0;
        ++frame_;
        return skip;
    }
};

} // namespace isaac::netfix::host_perf
