#pragma once

namespace isaac::netfix {
// Reads <game>/isaac-lan/netfix.ini into switches() (core/netfix/features.h) once per process and
// logs the result; later calls return at once. The native table loads it on first use; switches
// needed before the game's entry point (steam_invites, seam S95) load it there.
void loadSwitches();
} // namespace isaac::netfix
