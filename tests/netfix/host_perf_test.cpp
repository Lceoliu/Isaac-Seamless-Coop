// Portable host runtime & headless performance tests (core/netfix/host_perf.h).
#include "core/input_actions.h"
#include "core/netfix/features.h"
#include "core/netfix/host_perf.h"
#include "net/protocol.h"
#include "test_support.h"
#include <cstdlib>
#include <string>

using namespace isaac;
using namespace isaac::netfix;
using namespace isaac::netfix::host_perf;

namespace {

struct SwitchGuard {
    FeatureMask saved = switches().enabled();
    explicit SwitchGuard(FeatureMask mask) {
        switches().set(mask);
    }
    ~SwitchGuard() {
        switches().set(saved);
    }
};

void setEnvVar(const char* name, const char* value) {
#ifdef _WIN32
    _putenv_s(name, value ? value : "");
#else
    if (value)
        setenv(name, value, 1);
    else
        unsetenv(name);
#endif
}

void testSwitchOffParity() {
    SwitchGuard guard(0);
    for (unsigned slot = 0; slot < lan::maxPlayers; ++slot) {
        require(!suppressGuestPause(slot), "switch off -> never suppress pause");
        lan::InputFrame frame{};
        frame.values[input::action::menuPause] = lan::maxInputValue;
        frame.triggered = (1u << input::action::menuPause) | (1u << input::action::moveLeft);
        require(!filterGuestPause(slot, lan::Command::pause, 0, frame),
                "switch off -> pause command not ignored");
        require((frame.triggered & (1u << input::action::menuPause)) != 0,
                "switch off -> menuPause trigger preserved");
        require(frame.values[input::action::menuPause] == lan::maxInputValue,
                "switch off -> menuPause value preserved");
    }

    require(!skipHeadlessUi(false), "switch off -> skipHeadlessUi(false) is false");
    require(!skipHeadlessUi(true), "switch off -> skipHeadlessUi(true) is false");
    setEnvVar("NETFIX_HEADLESS_NULL_GL", "1");
    require(!nullGl(true, false), "switch off -> nullGl(true, false) is false even when env=1");
    setEnvVar("NETFIX_HEADLESS_NULL_GL", nullptr);

    HeadlessRenderPacer pacer(10);
    for (int i = 0; i < 12; ++i)
        require(!pacer.shouldSkipSwap(true), "switch off -> HeadlessRenderPacer never skips");
}

void testSuppressGuestPause() {
    // Only dedicated_host or only dedicated_isolation is insufficient.
    {
        SwitchGuard guard(bit(Feature::dedicatedHost));
        require(!suppressGuestPause(0) && !suppressGuestPause(1),
                "dedicated_host alone does not suppress guest pause");
    }
    {
        SwitchGuard guard(bit(Feature::dedicatedIsolation));
        require(!suppressGuestPause(0) && !suppressGuestPause(1),
                "dedicated_isolation alone does not suppress guest pause");
    }

    SwitchGuard guard(bit(Feature::dedicatedHost) | bit(Feature::dedicatedIsolation));
    require(!suppressGuestPause(0), "seat 0 is never suppressed");
    for (unsigned slot = 1; slot < lan::maxPlayers; ++slot)
        require(suppressGuestPause(slot), "guest slot is suppressed");

    // Seat 0 pause command and trigger remain intact.
    {
        lan::InputFrame seat0{};
        seat0.values[input::action::menuPause] = lan::maxInputValue;
        seat0.triggered = 1u << input::action::menuPause;
        require(!filterGuestPause(0, lan::Command::pause, 0, seat0), "seat 0 pause allowed");
        require((seat0.triggered & (1u << input::action::menuPause)) != 0,
                "seat 0 menuPause trigger kept");
    }

    // Guest slot: Command::pause ignored, menuPause cleared, gameplay inputs preserved.
    {
        lan::InputFrame guest{};
        guest.values[input::action::moveRight] = lan::maxInputValue;
        guest.values[input::action::menuPause] = lan::maxInputValue;
        guest.triggered = (1u << input::action::menuPause) | (1u << input::action::moveRight);
        require(filterGuestPause(3, lan::Command::pause, 0, guest), "guest Command::pause ignored");
        require((guest.triggered & (1u << input::action::menuPause)) == 0,
                "guest menuPause trigger cleared");
        require(guest.values[input::action::menuPause] == 0, "guest menuPause value cleared");
        require((guest.triggered & (1u << input::action::moveRight)) != 0 &&
                    guest.values[input::action::moveRight] == lan::maxInputValue,
                "guest gameplay inputs preserved");
    }

    // Guest slot: Command::resume ignored from non-owner, allowed from menuOwner.
    {
        lan::InputFrame guest{};
        guest.triggered = 1u << input::action::menuPause;
        require(filterGuestPause(2, lan::Command::resume, 0, guest),
                "non-owner guest Command::resume ignored");
        require((guest.triggered & (1u << input::action::menuPause)) == 0,
                "menuPause cleared on non-owner resume");

        guest.triggered = 1u << input::action::menuPause;
        require(!filterGuestPause(2, lan::Command::resume, 2, guest),
                "owner guest Command::resume allowed");
        require((guest.triggered & (1u << input::action::menuPause)) == 0,
                "menuPause still cleared on owner");
    }

    // Guest slot: Command::none still clears menuPause trigger without ignoring frame.
    {
        lan::InputFrame guest{};
        guest.triggered = (1u << input::action::menuPause) | (1u << input::action::shootUp);
        require(!filterGuestPause(1, lan::Command::none, 0, guest), "Command::none not ignored");
        require(guest.triggered == (1u << input::action::shootUp),
                "only menuPause bit cleared on Command::none");
    }
}

void testSkipHeadlessUi() {
    {
        SwitchGuard guard(bit(Feature::dedicatedHost));
        require(!skipHeadlessUi(true), "dedicated_host without fast_publish keeps UI");
    }
    {
        SwitchGuard guard(bit(Feature::fastPublish));
        require(!skipHeadlessUi(true), "fast_publish without dedicated_host keeps UI");
    }
    {
        SwitchGuard guard(bit(Feature::dedicatedHost) | bit(Feature::fastPublish));
        require(!skipHeadlessUi(false), "lobby/menu keeps UI even when both switches are on");
        require(skipHeadlessUi(true), "running dedicated session with fast_publish skips UI");
    }
}

void testHeadlessRenderPacer() {
    require(HeadlessRenderPacer::parseSkip(nullptr) == 0, "nullptr -> 0");
    require(HeadlessRenderPacer::parseSkip("") == 0, "empty -> 0");
    require(HeadlessRenderPacer::parseSkip("0") == 0, "0 -> 0");
    require(HeadlessRenderPacer::parseSkip("-5") == 0, "negative -> 0");
    require(HeadlessRenderPacer::parseSkip("abc") == 0, "non-numeric -> 0");
    require(HeadlessRenderPacer::parseSkip("10ms") == 0, "trailing garbage -> 0");
    require(HeadlessRenderPacer::parseSkip(" 10\t") == 10, "trimmed integer -> 10");
    require(HeadlessRenderPacer::parseSkip("1") == 1, "1 -> 1");

    const char* prior = std::getenv("NETFIX_HEADLESS_RENDER_SKIP");
    const std::string savedEnv = prior ? prior : "";
    const bool hadEnv = prior != nullptr;
    setEnvVar("NETFIX_HEADLESS_RENDER_SKIP", "3");
    HeadlessRenderPacer envPacer = HeadlessRenderPacer::fromEnv();
    require(envPacer.skipCount() == 3, "fromEnv reads NETFIX_HEADLESS_RENDER_SKIP=3");
    setEnvVar("NETFIX_HEADLESS_RENDER_SKIP", hadEnv ? savedEnv.c_str() : nullptr);

    SwitchGuard guard(bit(Feature::dedicatedHost) | bit(Feature::fastPublish));

    // skip = 0 -> disabled
    HeadlessRenderPacer disabled(0);
    for (int i = 0; i < 10; ++i)
        require(!disabled.shouldSkipSwap(true), "skip=0 never skips");

    // skip = 3 -> presents frame 0, skips 1..3, presents frame 4, skips 5..7
    require(!envPacer.shouldSkipSwap(true), "frame 0 presented");
    require(envPacer.shouldSkipSwap(true), "frame 1 skipped");
    require(envPacer.shouldSkipSwap(true), "frame 2 skipped");
    require(envPacer.shouldSkipSwap(true), "frame 3 skipped");
    require(!envPacer.shouldSkipSwap(true), "frame 4 presented");
    require(envPacer.shouldSkipSwap(true), "frame 5 skipped");

    // Leaving running session resets pacer so next session presents immediately.
    require(!envPacer.shouldSkipSwap(false), "non-running session never skips");
    require(!envPacer.shouldSkipSwap(true), "re-entering running session presents frame 0");

    // Lab visual capture active -> never skip swaps, and reset counter.
    require(envPacer.shouldSkipSwap(true), "frame 1 skipped before capture");
    require(!envPacer.shouldSkipSwap(true, true), "lab capture active -> never skips swap");
    require(!envPacer.shouldSkipSwap(true, false), "after lab capture -> presents frame 0");

    require(HeadlessRenderPacer::sceneSkip(nullptr, "99") == 9, "Legacy scene throttle changed");
    require(HeadlessRenderPacer::sceneSkip("false", "3") == 3, "Opt-out ignores scene throttle");
    require(HeadlessRenderPacer::sceneSkip("1", "3") == 59,
            "Authority mode needs a periodic presentation pulse");
    // Tier B suggested default: skip = 59 presents 1 out of every 60 frames.
    HeadlessRenderPacer pacer59(59);
    require(!pacer59.shouldSkipSwap(true), "skip=59 presents frame 0");
    for (int i = 1; i <= 59; ++i)
        require(pacer59.shouldSkipSwap(true), "skip=59 skips frames 1..59");
    require(!pacer59.shouldSkipSwap(true), "skip=59 presents frame 60");
}

void testNullGlPolicy() {
    require(!parseNullGl(nullptr), "nullptr -> false");
    require(!parseNullGl(""), "empty -> false");
    require(!parseNullGl("0"), "0 -> false");
    require(!parseNullGl("false"), "false -> false");
    require(parseNullGl("1"), "1 -> true");
    require(parseNullGl(" 1\t"), "trimmed 1 -> true");
    require(parseNullGl("true"), "true -> true");

    const char* prior = std::getenv("NETFIX_HEADLESS_NULL_GL");
    const std::string savedEnv = prior ? prior : "";
    const bool hadEnv = prior != nullptr;

    setEnvVar("NETFIX_HEADLESS_NULL_GL", "1");
    {
        SwitchGuard guard(bit(Feature::dedicatedHost));
        require(!nullGl(true, false), "dedicated_host alone -> nullGl false");
    }
    {
        SwitchGuard guard(bit(Feature::fastPublish));
        require(!nullGl(true, false), "fast_publish alone -> nullGl false");
    }
    {
        SwitchGuard guard(bit(Feature::dedicatedHost) | bit(Feature::fastPublish));
        require(!nullGl(false, false), "non-running session -> nullGl false");
        require(nullGl(true, false),
                "dedicated_host + fast_publish + running + env=1 -> nullGl true");
        require(!nullGl(true, true), "visual capture keeps GL drawing enabled");

        setEnvVar("NETFIX_HEADLESS_NULL_GL", "0");
        require(!nullGl(true, false), "in-session toggle env=0 -> nullGl false");

        setEnvVar("NETFIX_HEADLESS_NULL_GL", "1");
        require(nullGl(true, false), "in-session toggle env=1 -> nullGl true");
    }

    setEnvVar("NETFIX_HEADLESS_NULL_GL", hadEnv ? savedEnv.c_str() : nullptr);
}

} // namespace

int main(int argc, char** argv) {
    return runTests(argc, argv,
                    {{"switch-off-parity", testSwitchOffParity},
                     {"suppress-guest-pause", testSuppressGuestPause},
                     {"skip-headless-ui", testSkipHeadlessUi},
                     {"headless-render-pacer", testHeadlessRenderPacer},
                     {"null-gl-policy", testNullGlPolicy}});
}
