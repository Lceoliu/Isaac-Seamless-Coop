#pragma once
#include "core/netfix/diag.h"
#include <string>

// The process-wide diagnostics trace (switch [features] diagnostics). Windows side of
// core/netfix/trace.h: QueryPerformanceCounter as the clock, the launch's log directory as
// the place, the netfix build as the identity.
namespace isaac::netfix::diag {
// Installs the sink once per process when `on`; returns the trace path (empty when off or
// when the log directory is not known yet). The writer is never destroyed: it flushes every
// 100 ms, and joining its thread during process exit could deadlock the loader lock.
std::wstring start(bool on, const std::string& switches);
// A Lua mark (damage, screen_player, screen_shot, spawn); false when the trace is off or the
// name is unknown.
bool mark(const char* name, unsigned slot, const double* values, unsigned count);
} // namespace isaac::netfix::diag
