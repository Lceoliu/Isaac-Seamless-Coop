#pragma once
#include <array>
#include <cstdint>

// netfix switch `ui` on the engine side (outer docs/DESIGN_UI.md 4.5): the players' minimap marks.
//
// Upstream draws a dot per player on the minimap with ImGui at SwapBuffers
// (the engine frontend, frontend.cpp map()), from a colour table of four entries indexed by the
// player number, which reads past its end for P5-P10 (seats go up to 10). With switch ui
// netfix/ui.lua draws the marks in the game's own art right after the native minimap
// (bridge/app/main.lua _IsaacLanMinimapRender), so the ImGui dots are skipped; without it the dots
// stay, with the eight colours below (upstream's four, then the same for the other four outline
// colours, presentation/player_outlines.h). netfix/ui.lua M.PALETTE is the same table.
namespace isaac::netfix::ui {
// 0xRRGGBB per player number (index 0 = P1).
inline constexpr std::array<std::uint32_t, 10> markColors{0xf04b4b, 0x56a6ff, 0xf9db42, 0x5ee270,
                                                          0xf28c3e, 0xb27aee, 0x42d4d0, 0xee78b6,
                                                          0x85c7ca, 0xdb976c};
// ImGui's packed colour (IM_COL32: alpha << 24 | blue << 16 | green << 8 | red) of a palette
// position at `alpha` (0..1); positions past the table wrap instead of reading past it.
constexpr std::uint32_t dotColor(unsigned position, float alpha) {
    const auto rgb = markColors[position % markColors.size()];
    const float clamped = alpha < 0 ? 0 : (alpha > 1 ? 1 : alpha);
    const auto a = static_cast<std::uint32_t>(clamped * 255);
    return a << 24 | (rgb & 0xff) << 16 | (rgb >> 8 & 0xff) << 8 | (rgb >> 16 & 0xff);
}
// Set by src/netfix/lua_binding.cpp when it registers native.netfix: true while switch ui is on
// (netfix/ui.lua then draws the marks). No source (offline tests, tools): upstream's dots.
inline bool (*marksSource)() = nullptr;
inline bool ownsMinimapMarks() {
    return marksSource && marksSource();
}
} // namespace isaac::netfix::ui
