#pragma once
#include <string>

namespace isaac::netfix::headless_gl {

// Installs Tier C null-GL MinHook detours once while an OpenGL context is current, gated on
// `dedicated_host` + `fast_publish` switches. Also caches whether lab visual capture is active so
// neither rendering nor swap suppression affects captured frames.
void install(const std::wstring& labRoot, void (*logger)(const std::string&));

// Updates the per-frame null-GL gate; lab capture always retains drawing.
void beginSwap(bool runningSession);

// Tier B SwapBuffers pacer (`HeadlessRenderPacer`), returning true when originalSwap() should be
// skipped for this frame.
bool shouldSkipSwap(bool runningSession);
// Native scene pacing is separate from SwapBuffers/frontend polling.
bool shouldSkipScene(bool stableTftHost);
bool shouldSkipUi(bool runningSession);
bool idleLobby(bool emptyHostLobby);

} // namespace isaac::netfix::headless_gl
