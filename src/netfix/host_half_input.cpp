#include "netfix/host_half_input.h"
#include "core/netfix/features.h"
#include "diagnostics/runtime_log.h"
#include "engine/input.h"
#include "net/session.h"
#include <optional>
#include <string>

namespace isaac::netfix {
// The live session (null outside one): defined in lua_binding.cpp with the accessor
// runtime::bind gave native.netfix.
lan::Session* liveSession();

namespace {
lan::InputFrame preview{};
std::optional<input::PresentationInputScope> scope;
bool reported = false;

bool begin(int slot) {
    if (!switches().enabled(Feature::hostHalfInput) || slot < 0 || scope)
        return false;
    auto* session = liveSession();
    if (!session || !session->isHost() || session->phase() != lan::Phase::running)
        return false;
    preview = input::previewPhysicalInput();
    preview.triggered = 0;
    scope.emplace(preview, slot + 1);
    if (!reported) {
        reported = true;
        logging::write("netfix host_half_input active slot=" + std::to_string(slot));
    }
    return true;
}
void end() {
    scope.reset();
}
const HostHalfInputHook hook{begin, end};
struct Install {
    Install() {
        hostHalfInputHook = &hook;
    }
} install;
} // namespace
} // namespace isaac::netfix
