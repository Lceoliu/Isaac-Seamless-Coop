// The mode's own row in the native pause menu, Repentance+ (netfix/pause/pause_row.h).
//
// Facts (J514, read from the executable; outer build/tft/ui3/section3.md has the addresses):
//   * PauseScreen lives at Game + layout::game::pauseMenu; +0 page (0 closed, 1 root, 2 options,
//     3 my stuff), +4 sprite choice (1 = the small menu), +8 selection. PauseScreen::Update
//     (upstream's pauseMenuControls) wraps the selection at 0..3 and dispatches Confirm through
//     a four-entry jump table: 0 hide (resume), 1 options, 2 my stuff, 3 exit.
//   * The small menu's sprite (gfx/ui/PauseScreen_small.anm2) is the ANM2 at PauseScreen + 0x140
//     (PauseScreen::Init loads it there); its Paper layer is one frame with the four rows printed
//     on it, the cursor is the overlay animation "Cursor" on layer Cursor, frame = selection.
//   * ANM2 layer states: layout::sprite::layers / layerCount, layout::spriteLayer::size apart;
//     +0 the layer's data (name std::string at +8, as ANM2::GetLayer compares it), +0x74 visible
//     (PauseScreen::Update hides the My Stuff page's BackKey layer through it).
#include "netfix/pause/pause_row.h"
#include "core/netfix/pause_row.h"
#include "engine/versions/repentance_plus/entrypoints.h"
#include "engine/versions/repentance_plus/layout.h"
#include "engine/versions/repentance_plus/menu_state.h"
#include <windows.h>
#include <string_view>

namespace isaac::netfix::pause_row {
namespace {
namespace globals = engine::repentance_plus::globals;
namespace layout = engine::repentance_plus::layout;
using Address = std::uintptr_t;

constexpr unsigned smallSprite = 0x140; // PauseScreen: the small menu's ANM2
constexpr unsigned spriteChoice = 0x4;  // PauseScreen: 1 = the small menu is drawn
constexpr int smallChoice = 1;
constexpr unsigned layerName = 0x8;     // layer data: name (std::string)
constexpr unsigned layerVisible = 0x74; // layer state: visible
constexpr int maxLayers = 64;
constexpr ULONGLONG staleMs = 250;
constexpr std::string_view hiddenLayers[] = {"Paper", "Cursor"};

lua::API lua{};
Address image = 0;
State row;
bool hidden = false;
ULONGLONG lastCall = 0;

template <class T> T& at(Address object, unsigned offset) {
    return *reinterpret_cast<T*>(object + offset);
}
// MSVC std::string: 16-byte inline buffer or a pointer, size at +0x10, capacity at +0x14.
std::string_view text(Address string) {
    const auto size = at<std::uint32_t>(string, 0x10);
    const auto capacity = at<std::uint32_t>(string, 0x14);
    if (size > 256 || capacity < size)
        return {};
    const auto chars =
        capacity >= 16 ? at<const char*>(string, 0) : reinterpret_cast<const char*>(string);
    return chars ? std::string_view(chars, size) : std::string_view{};
}
Address menu() {
    const auto game = image ? at<Address>(image, globals::game) : 0;
    return game ? game + layout::game::pauseMenu : 0;
}
bool onRoot(Address m) {
    return m && at<int>(m, 0) == engine::repentance_plus::pausePage::root &&
           at<int>(m, spriteChoice) == smallChoice;
}
void showLayers(Address m, bool visible) {
    if (!m)
        return;
    const auto sprite = m + smallSprite;
    const auto first = at<Address>(sprite, layout::sprite::layers);
    const int count = at<int>(sprite, layout::sprite::layerCount);
    if (!first || count <= 0 || count > maxLayers)
        return;
    for (int i = 0; i < count; ++i) {
        const auto layer = first + i * layout::spriteLayer::size;
        const auto data = at<Address>(layer, layout::spriteLayer::data);
        if (!data)
            continue;
        const auto name = text(data + layerName);
        for (const auto wanted : hiddenLayers)
            if (name == wanted)
                at<bool>(layer, layerVisible) = visible;
    }
}
void release() {
    if (hidden)
        showLayers(menu(), true);
    hidden = false;
    reset(row);
}
bool fresh() {
    return lastCall && GetTickCount64() - lastCall <= staleMs;
}

int pauseRow(lua_State* L) {
    const bool on = lua.getTop(L) >= 1 && lua.toBoolean(L, 1) != 0;
    const bool close = lua.getTop(L) >= 2 && lua.toBoolean(L, 2) != 0;
    const bool stuff = lua.getTop(L) >= 3 && lua.toBoolean(L, 3) != 0;
    if (!image)
        image = reinterpret_cast<Address>(GetModuleHandleW(nullptr));
    const auto m = menu();
    lua.createTable(L, 0, 8);
    if (!on || !onRoot(m)) {
        release();
        lastCall = on ? GetTickCount64() : 0;
        lua.pushBoolean(L, false);
        lua.setField(L, -2, "active");
        if (m) {
            lua.pushInteger(L, at<int>(m, 0));
            lua.setField(L, -2, "page");
        }
        return 1;
    }
    lastCall = GetTickCount64();
    if (close)
        pause_row::close(row);
    row.stuff = stuff;
    if (!hidden) {
        showLayers(m, false);
        hidden = true;
    }
    const auto sprite = m + smallSprite;
    const auto state = sprite + layout::sprite::animation;
    const auto data = at<Address>(state, layout::animationState::data);
    lua.pushBoolean(L, true);
    lua.setField(L, -2, "active");
    lua.pushBoolean(L, row.extra);
    lua.setField(L, -2, "extra");
    lua.pushBoolean(L, row.panel);
    lua.setField(L, -2, "panel");
    lua.pushBoolean(L, row.panel && row.page == stuffPage);
    lua.setField(L, -2, "stuff");
    lua.pushInteger(L, drain(row));
    lua.setField(L, -2, "actions");
    lua.pushInteger(L, at<int>(m, layout::pauseMenu::selection));
    lua.setField(L, -2, "selection");
    lua.pushInteger(L, at<int>(m, 0));
    lua.setField(L, -2, "page");
    const auto anim = data ? text(data + layout::animationData::name) : std::string_view{};
    lua.pushString(L, std::string(anim).c_str());
    lua.setField(L, -2, "anim");
    lua.pushNumber(L, at<float>(state, layout::animationState::frame));
    lua.setField(L, -2, "frame");
    return 1;
}

bool input(std::uintptr_t executable, int action, bool pressed, bool isTriggered) {
    if (!lastCall)
        return false;
    if (!image)
        image = executable;
    const auto m = menu();
    if (!fresh() || !onRoot(m)) {
        const bool stale = !fresh();
        release();
        if (stale)
            lastCall = 0;
        return false;
    }
    if (!isTriggered)
        return held(row, pressed);
    if (!pressed)
        return false;
    const auto step = triggered(row, at<int>(m, layout::pauseMenu::selection), action);
    if (step.selection >= 0)
        at<int>(m, layout::pauseMenu::selection) = step.selection;
    return step.swallow;
}
} // namespace

bool bind(lua_State* L, lua::Module module) {
    if (!lua.load(module,
                  {lua::Symbol::pushClosure, lua::Symbol::setField, lua::Symbol::pushBoolean,
                   lua::Symbol::pushString, lua::Symbol::pushInteger, lua::Symbol::pushNumber,
                   lua::Symbol::getTop, lua::Symbol::toBoolean, lua::Symbol::createTable}))
        return false;
    image = reinterpret_cast<Address>(GetModuleHandleW(nullptr));
    lua.pushClosure(L, pauseRow, 0);
    lua.setField(L, -2, "pause_row");
    inputHook = input;
    return true;
}
} // namespace isaac::netfix::pause_row
