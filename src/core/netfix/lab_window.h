#pragma once

// Lab-only window policy (netfix/lab): the ShowWindow command a game window gets instead of one
// that would activate it. Values are the SW_ constants of winuser.h, spelled out so this stays
// portable and testable offline.
namespace isaac::netfix::lab {
inline constexpr int swShowNormal = 1, swShowMinimized = 2, swShowMaximized = 3,
                     swShowNoActivate = 4, swShow = 5, swShowMinNoActive = 7, swShowNa = 8,
                     swRestore = 9, swShowDefault = 10;

constexpr int nonActivatingShow(int command) {
    switch (command) {
    case swShowNormal:
    case swRestore:
    case swShowDefault:
        return swShowNoActivate;
    case swShow:
    case swShowMaximized: // no "maximize without activation" exists; keep the size, do not activate
        return swShowNa;
    case swShowMinimized:
        return swShowMinNoActive;
    default:
        return command; // SW_HIDE, SW_MINIMIZE and the non-activating commands already are
    }
}
} // namespace isaac::netfix::lab
