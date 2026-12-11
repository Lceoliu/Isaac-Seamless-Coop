#pragma once
#include "core/netfix/code_patch.h"
#include <cstdint>

// Writes a checked byte of the game's code (core/netfix/code_patch.h decides). Used by the
// netfix modules that flip one engine byte on a mode's request and put it back afterwards.
namespace isaac::netfix::code_patch {
// Brings the site in the executable loaded at `image` to the wanted state: the mode's value when
// patched, the engine's own byte otherwise. Returns true when the byte now holds that value;
// false, writing nothing, when the window does not read as the site says or the page cannot be
// made writable (logged once per call). Main thread, never inside the code being changed.
bool apply(std::uintptr_t image, const Site& site, bool patched);
} // namespace isaac::netfix::code_patch
