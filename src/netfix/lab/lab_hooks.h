#pragma once

// Lab-only start-up helpers, called from upstream's src/app/bootstrap.cpp (seams S25, S26) and
// active only in an isolated lab profile with their environment variable set:
//
//   NETFIX_LAB_NO_ACTIVATE=1   the game window never activates itself: the game's imports of
//                              SetForegroundWindow, BringWindowToTop and SetFocus become no-ops,
//                              ShowWindow gets the non-activating command
//                              (core/netfix/lab_window.h)
//   NETFIX_LAB_HOOK_TIMING=1   every MinHook MH_EnableHook / MH_ApplyQueued call during start-up is
//                              timed and written to startup.log (the probe links them through
//                              ld --wrap, see netfix/build.cmake)
//
// Without the variables nothing is replaced and the timing wrappers only forward the call.
namespace isaac::netfix::lab {
using ReplaceImport = bool (*)(const char* name, void* replacement);
// Replaces the activation imports when NETFIX_LAB_NO_ACTIVATE=1; logs what it did. Called only in
// the isolated lab profile (seam S26), so it also records that this process runs in one.
void preventActivation(ReplaceImport replace);
// True once preventActivation ran: the game started in the isolated lab profile. Lab-only knobs of
// our Lua modules (native.netfix.lab()) are refused otherwise.
bool isolatedProfile();
} // namespace isaac::netfix::lab
