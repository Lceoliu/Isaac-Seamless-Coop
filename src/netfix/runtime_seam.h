#pragma once
// Included by src/runtime/session.cpp only (seam S09). Two effects there:
//   1. declares the netfix native table that runtime::bind registers (seam S10);
//   2. makes ISAAC_LAN_VERSION in that file the netfix build version, e.g.
//      "0.13.1+netfix.1". Its two uses are the session's build identity (the
//      compatibility preflight) and the Steam lobby identity, so mismatched
//      builds show both versions. Loader updates, update notices, feedback and
//      packaging keep the plain upstream version from the VERSION file.
#include "core/netfix/dedicated_host.h" // dedicated::enabled at seam S56
#include "core/netfix/diag.h"           // NETFIX_DIAG at the diagnostics seams S15-S18
#include "engine/lua_api.h"
#include "net/session.h"

namespace isaac::netfix {
// Adds the `netfix` table to the native table on top of the Lua stack. The
// first call also loads netfix.ini. `current` returns the live session or null.
bool bind(lua_State* state, lua::Module module, lan::Session* (*current)());
// Seam S29: the input sequence that was just sampled on this end (native.netfix.sampled()).
void inputSampled(std::uint32_t sequence);
// Seam S106: after each session poll; writes one run-log line per connection once the peer's
// capability list arrived: netfix_caps seat=<n> role=<host|guest> local=... peer=... effective=...
void logNegotiated(const lan::Session& session);
} // namespace isaac::netfix

#ifndef NETFIX_SESSION_VERSION
#error "NETFIX_SESSION_VERSION comes from netfix/build.cmake"
#endif
#undef ISAAC_LAN_VERSION
#define ISAAC_LAN_VERSION NETFIX_SESSION_VERSION
