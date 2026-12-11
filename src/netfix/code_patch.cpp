// The native half of core/netfix/code_patch.h (interface: netfix/code_patch.h).
#include "netfix/code_patch.h"
#include "diagnostics/runtime_log.h"
#include <windows.h>
#include <cstring>
#include <string>

namespace isaac::netfix::code_patch {
bool apply(std::uintptr_t image, const Site& site, bool patched) {
    if (!image)
        return false;
    Bytes current{};
    std::memcpy(current.data(), reinterpret_cast<const void*>(image + site.rva), window);
    const auto decision = decide(site, current, patched);
    if (decision.step == Step::keep)
        return true;
    if (decision.step == Step::refuse) {
        logging::write(std::string("netfix code patch refused: ") + site.name);
        return false;
    }
    auto* target = reinterpret_cast<std::uint8_t*>(image + site.rva + site.offset);
    DWORD protection = 0;
    if (!VirtualProtect(target, 1, PAGE_EXECUTE_READWRITE, &protection)) {
        logging::write(std::string("netfix code patch not writable: ") + site.name);
        return false;
    }
    *target = decision.value;
    DWORD unused = 0;
    VirtualProtect(target, 1, protection, &unused);
    FlushInstructionCache(GetCurrentProcess(), target, 1);
    return true;
}
} // namespace isaac::netfix::code_patch
