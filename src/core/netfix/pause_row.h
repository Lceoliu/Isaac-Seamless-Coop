#pragma once
#include "core/input_actions.h"
#include <cstdint>

// The mode's own row in the native pause menu (outer docs/tft/tasks/UI3, section 3): one more
// choice between MY STUFF and EXIT GAME that opens the mode's own page, and that page's input. U4:
// while the mode asks for it (`stuff`), Confirm on MY STUFF opens the mode's own Stuff page instead
// of the engine's (every player's items, outer docs/tft/tasks/U4); `page` says which one is open.
//
// The engine's pause menu has four fixed choices (Repentance+: resume 0, options 1, my stuff 2,
// exit 3; PauseScreen::Update wraps the selection at 0..3 and dispatches Confirm on it), printed on
// one paper sprite. The extra row is virtual: while it is selected the native selection stays on
// my stuff (2) and the mode draws the whole menu itself (src/netfix/pause/pause_row.h). These are
// the portable decisions taken on each triggered menu action of the pause menu's own input
// (seam S140); everything here is local display and input, nothing goes on the wire.
namespace isaac::netfix::pause_row {
inline constexpr int myStuffSelection = 2, exitSelection = 3;
// Which of the mode's pages is open.
inline constexpr int rowPage = 1, stuffPage = 2;

struct State {
    bool extra = false;   // the virtual row is selected
    bool panel = false;   // the mode's page is open: every menu input is the page's
    bool stuff = false;   // the mode takes MY STUFF (set by the mode every call)
    int page = 0;         // the open page: rowPage, stuffPage (0 = none)
    unsigned actions = 0; // triggered actions while the page is open (bit per action id < 32)
};

// What the pause menu's input query does with one action: swallow it (the engine sees nothing)
// and, when `selection` >= 0, set the native selection to that value first.
struct Step {
    bool swallow = false;
    int selection = -1;
};

inline unsigned actionBit(int action) {
    return action >= 0 && action < 32 ? 1u << action : 0u;
}

// A triggered action on the menu's root page, the native selection being `selection`.
inline Step triggered(State& state, int selection, int action) {
    namespace a = ::isaac::input::action;
    if (state.panel) {
        state.actions |= actionBit(action);
        return {true, -1};
    }
    if (state.extra) {
        if (action == a::menuDown) {
            state.extra = false;
            return {true, exitSelection};
        }
        if (action == a::menuUp) {
            state.extra = false;
            return {true, myStuffSelection};
        }
        if (action == a::menuConfirm) {
            state.panel = true;
            state.page = rowPage;
            state.actions = 0;
            return {true, -1};
        }
        // Back and Pause keep their native meaning (resume, upstream's intent()); the rest of the
        // actions mean nothing on the root page.
        return {};
    }
    if (selection == myStuffSelection && action == a::menuDown) {
        state.extra = true;
        return {true, -1};
    }
    if (state.stuff && selection == myStuffSelection && action == a::menuConfirm) {
        state.panel = true;
        state.page = stuffPage;
        state.actions = 0;
        return {true, -1};
    }
    if (selection == exitSelection && action == a::menuUp) {
        state.extra = true;
        return {true, myStuffSelection};
    }
    return {};
}

// A held (pressed / value) query: swallowed while the page is open, so nothing behind it moves.
inline bool held(const State& state, bool pressed) {
    return state.panel && pressed;
}

// The menu left its root page, closed, or the mode stopped asking for the row.
inline void reset(State& state) {
    state = State{};
}

// The mode closes its open page (the menu stays on its root page, the row as it was).
inline void close(State& state) {
    state.panel = false;
    state.page = 0;
}

// The actions recorded for the page since the last call; clears them.
inline unsigned drain(State& state) {
    const unsigned value = state.actions;
    state.actions = 0;
    return value;
}

// Set by src/netfix/pause/pause_row_repentance_plus.cpp when it registers native.netfix.pause_row;
// null elsewhere (other backends, the engine's offline tests): the menu's input is untouched.
inline bool (*inputHook)(std::uintptr_t image, int action, bool pressed, bool triggered) = nullptr;
// From the pause menu's input query (engine/versions/common/input.cpp, seam S140), for every
// value / pressed / triggered query the menu makes while it reads local input: true = swallow it.
inline bool take(std::uintptr_t image, int action, bool pressed, bool triggered) {
    return inputHook && inputHook(image, action, pressed, triggered);
}
} // namespace isaac::netfix::pause_row
