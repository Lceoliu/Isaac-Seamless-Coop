#pragma once
#include "presentation/player_outlines.h"
// netfix-seam:begin S67 roster view for the outline colours
#include "core/netfix/roster.h"
// netfix-seam:end S67
namespace isaac::presentation::outlines {
using Color = std::array<float, 11>;
inline unsigned participants = 0;
inline unsigned scoutEmoteOnly = 0;
inline std::optional<unsigned> controllerSlot(int controller) {
    // netfix-seam:begin S68 roster: an outline has its player number's colour (P1's for the first)
    return ::isaac::netfix::roster::colorIndex(
        controller > 0 ? playerOutlineSlot(controller - 1, participants) : std::nullopt);
    // netfix-seam:end S68
}
inline Color nativeColor(unsigned slot) {
    const auto& color = playerOutlineColors[slot];
    return {color.red, color.green, color.blue, 1, 0, 0, 0, 0, color.red, color.green, color.blue};
}
} // namespace isaac::presentation::outlines
