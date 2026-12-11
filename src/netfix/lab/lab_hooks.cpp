#include "netfix/lab/lab_hooks.h"
#include "core/netfix/lab_window.h"
#include "diagnostics/runtime_log.h"
#include <windows.h>
#include <MinHook.h>
#include <cstdio>
#include <string>

namespace isaac::netfix::lab {
namespace {
bool environmentFlag(const wchar_t* name) {
    wchar_t value[8]{};
    const auto length = GetEnvironmentVariableW(name, value, 8);
    return length == 1 && value[0] == L'1';
}

BOOL WINAPI noForeground(HWND) {
    return TRUE;
}
BOOL WINAPI noBringToTop(HWND) {
    return TRUE;
}
HWND WINAPI noFocus(HWND) {
    return GetFocus();
}
BOOL WINAPI quietShow(HWND window, int command) {
    return ShowWindow(window, nonActivatingShow(command));
}

// MinHook timing: Freeze() in every MH_EnableHook / MH_ApplyQueued walks a snapshot of all
// threads of the system; these wrappers show how much of the start-up that costs.
struct HookTiming {
    bool on = environmentFlag(L"NETFIX_LAB_HOOK_TIMING");
    unsigned calls = 0;
    double total = 0;
    LARGE_INTEGER frequency{};
    HookTiming() {
        QueryPerformanceFrequency(&frequency);
    }
};
HookTiming& timing() {
    static HookTiming value;
    return value;
}
template <class Call> MH_STATUS timed(const char* what, Call call) {
    auto& t = timing();
    if (!t.on)
        return call();
    LARGE_INTEGER begin{}, end{};
    QueryPerformanceCounter(&begin);
    const auto status = call();
    QueryPerformanceCounter(&end);
    const double ms = 1000.0 * static_cast<double>(end.QuadPart - begin.QuadPart) /
                      static_cast<double>(t.frequency.QuadPart);
    ++t.calls;
    t.total += ms;
    if (t.calls > 400) // start-up needs far fewer; later room changes must not flood the log
        return status;
    char line[160];
    std::snprintf(line, sizeof(line), "netfix_hook_timing call=%s n=%u ms=%.2f total_ms=%.1f", what,
                  t.calls, ms, t.total);
    logging::write(line);
    return status;
}
bool isolated = false;
} // namespace

bool isolatedProfile() {
    return isolated;
}

void preventActivation(ReplaceImport replace) {
    isolated = true;
    if (!environmentFlag(L"NETFIX_LAB_NO_ACTIVATE"))
        return;
    std::string done;
    const struct {
        const char* name;
        void* function;
    } imports[] = {{"SetForegroundWindow", reinterpret_cast<void*>(noForeground)},
                   {"BringWindowToTop", reinterpret_cast<void*>(noBringToTop)},
                   {"SetFocus", reinterpret_cast<void*>(noFocus)},
                   {"ShowWindow", reinterpret_cast<void*>(quietShow)}};
    for (const auto& item : imports)
        done += std::string(done.empty() ? "" : ",") + item.name +
                (replace(item.name, item.function) ? "" : ":not_imported");
    logging::write("netfix_lab_no_activate=ON " + done);
}
} // namespace isaac::netfix::lab

// ld --wrap targets (netfix/build.cmake): calls to MH_EnableHook / MH_ApplyQueued from the other
// objects of the probe arrive here; __real_ is MinHook's own function.
extern "C" {
MH_STATUS WINAPI __real_MH_EnableHook(LPVOID target);
MH_STATUS WINAPI __real_MH_ApplyQueued(VOID);
MH_STATUS WINAPI __wrap_MH_EnableHook(LPVOID target) {
    return isaac::netfix::lab::timed("MH_EnableHook",
                                     [target] { return __real_MH_EnableHook(target); });
}
MH_STATUS WINAPI __wrap_MH_ApplyQueued(VOID) {
    return isaac::netfix::lab::timed("MH_ApplyQueued", [] { return __real_MH_ApplyQueued(); });
}
}
