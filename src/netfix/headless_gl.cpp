#include "netfix/headless_gl.h"
#include "core/netfix/features.h"
#include "core/netfix/host_perf.h"
#include <windows.h>
#include <GL/gl.h>
#include <MinHook.h>
#include <algorithm>
#include <atomic>
#include <cstdint>
#include <filesystem>
#include <vector>

namespace isaac::netfix::headless_gl {
namespace {

std::atomic<bool> g_null{false};
bool labCaptureActive = false;
bool capturePolicyReady = false;

using DrawArraysFn = void(APIENTRY*)(GLenum mode, GLint first, GLsizei count);
using DrawElementsFn = void(APIENTRY*)(GLenum mode, GLsizei count, GLenum type,
                                       const void* indices);
using DrawArraysInstancedFn = void(APIENTRY*)(GLenum mode, GLint first, GLsizei count,
                                              GLsizei instancecount);
using DrawElementsInstancedFn = void(APIENTRY*)(GLenum mode, GLsizei count, GLenum type,
                                                const void* indices, GLsizei instancecount);
using DrawRangeElementsFn = void(APIENTRY*)(GLenum mode, GLuint start, GLuint end, GLsizei count,
                                            GLenum type, const void* indices);
DrawArraysFn o_glDrawArrays = nullptr;
DrawElementsFn o_glDrawElements = nullptr;
DrawArraysInstancedFn o_glDrawArraysInstanced = nullptr;
DrawElementsInstancedFn o_glDrawElementsInstanced = nullptr;
DrawRangeElementsFn o_glDrawRangeElements = nullptr;

void APIENTRY d_glDrawArrays(GLenum mode, GLint first, GLsizei count) {
    if (g_null.load(std::memory_order_relaxed))
        return;
    o_glDrawArrays(mode, first, count);
}

void APIENTRY d_glDrawElements(GLenum mode, GLsizei count, GLenum type, const void* indices) {
    if (g_null.load(std::memory_order_relaxed))
        return;
    o_glDrawElements(mode, count, type, indices);
}

void APIENTRY d_glDrawArraysInstanced(GLenum mode, GLint first, GLsizei count,
                                      GLsizei instancecount) {
    if (g_null.load(std::memory_order_relaxed))
        return;
    o_glDrawArraysInstanced(mode, first, count, instancecount);
}

void APIENTRY d_glDrawElementsInstanced(GLenum mode, GLsizei count, GLenum type,
                                        const void* indices, GLsizei instancecount) {
    if (g_null.load(std::memory_order_relaxed))
        return;
    o_glDrawElementsInstanced(mode, count, type, indices, instancecount);
}

void APIENTRY d_glDrawRangeElements(GLenum mode, GLuint start, GLuint end, GLsizei count,
                                    GLenum type, const void* indices) {
    if (g_null.load(std::memory_order_relaxed))
        return;
    o_glDrawRangeElements(mode, start, end, count, type, indices);
}

bool validProc(void* address) {
    const auto value = reinterpret_cast<std::uintptr_t>(address);
    return value > 4 && value != static_cast<std::uintptr_t>(-1);
}

template <class Fn>
bool hookTarget(void* target, Fn detour, Fn* original, std::vector<void*>& seen, const char* name,
                void (*logger)(const std::string&)) {
    if (!validProc(target))
        return false;
    if (std::find(seen.begin(), seen.end(), target) != seen.end())
        return false;
    seen.push_back(target);
    if (MH_CreateHook(target, reinterpret_cast<void*>(detour),
                      reinterpret_cast<void**>(original)) != MH_OK ||
        MH_EnableHook(target) != MH_OK) {
        if (logger)
            logger(std::string("headless_gl_hook_failed=") + name);
        return false;
    }
    return true;
}

host_perf::HeadlessRenderPacer& pacer() {
    static host_perf::HeadlessRenderPacer instance = host_perf::HeadlessRenderPacer::fromEnv();
    return instance;
}

} // namespace

void install(const std::wstring& labRoot, void (*logger)(const std::string&)) {
    if (!capturePolicyReady) {
        capturePolicyReady = true;
        std::error_code ec;
        labCaptureActive =
            !labRoot.empty() &&
            std::filesystem::exists(std::filesystem::path(labRoot) / L".isaac-lan-lab", ec) &&
            std::filesystem::exists(std::filesystem::path(labRoot) / L"visual-capture.test", ec);
    }
    if (!switches().enabled(Feature::dedicatedHost) || !switches().enabled(Feature::fastPublish))
        return;
    static bool installed = false;
    if (installed || !wglGetCurrentContext())
        return;
    HMODULE opengl32 = GetModuleHandleW(L"opengl32.dll");
    if (!opengl32)
        return;
    installed = true;
    std::vector<void*> seen;
    unsigned count = 0;
    auto api = [&](const char* name, auto detour, auto* original) {
        if (hookTarget(reinterpret_cast<void*>(GetProcAddress(opengl32, name)), detour, original,
                       seen, name, logger))
            ++count;
    };
    auto ext = [&](const char* name, auto detour, auto* original) {
        if (hookTarget(reinterpret_cast<void*>(wglGetProcAddress(name)), detour, original, seen,
                       name, logger))
            ++count;
    };
    api("glDrawArrays", d_glDrawArrays, &o_glDrawArrays);
    api("glDrawElements", d_glDrawElements, &o_glDrawElements);
    ext("glDrawArraysInstanced", d_glDrawArraysInstanced, &o_glDrawArraysInstanced);
    ext("glDrawElementsInstanced", d_glDrawElementsInstanced, &o_glDrawElementsInstanced);
    ext("glDrawRangeElements", d_glDrawRangeElements, &o_glDrawRangeElements);
    if (logger)
        logger("headless_gl=READY hooks=" + std::to_string(count) +
               " render_skip=" + std::to_string(pacer().skipCount()));
}

void beginSwap(bool runningSession) {
    g_null.store(host_perf::nullGl(runningSession, labCaptureActive), std::memory_order_relaxed);
}

bool shouldSkipUi(bool runningSession) {
    return !labCaptureActive && host_perf::skipHeadlessUi(runningSession);
}

bool idleLobby(bool emptyHostLobby) {
    static const bool optedIn = host_perf::parseNullGl(std::getenv("NETFIX_HEADLESS_IDLE_LOBBY"));
    return emptyHostLobby && optedIn && capturePolicyReady && !labCaptureActive &&
           host_perf::skipHeadlessUi(true);
}

bool shouldSkipSwap(bool runningSession) {
    return pacer().shouldSkipSwap(runningSession, labCaptureActive);
}

bool shouldSkipScene(bool stableTftHost) {
    static host_perf::HeadlessRenderPacer scene(
        host_perf::HeadlessRenderPacer::sceneSkip(std::getenv("NETFIX_HEADLESS_AUTHORITY_ONLY"),
                                                  std::getenv("NETFIX_HEADLESS_SCENE_SKIP")));
    return capturePolicyReady &&
           scene.shouldSkipSwap(stableTftHost, labCaptureActive);
}

} // namespace isaac::netfix::headless_gl
