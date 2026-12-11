#pragma once
#include <array>
#include <cstddef>
#include <cstdint>

// One checked byte in the game's code: a site is a window of the engine's own bytes around the
// byte a mode flips between the engine's value and its own (outer docs/tft U5, native part 2a).
// Portable decisions only; the native writer is src/netfix/code_patch.h, the sites are named in
// the backend that uses them (for example src/netfix/hud/hud_repentance_plus.cpp).
namespace isaac::netfix::code_patch {
inline constexpr std::size_t window = 16;
using Bytes = std::array<std::uint8_t, window>;

struct Site {
    const char* name;
    std::uint32_t rva;        // the window's start in the executable's image
    Bytes bytes;              // the engine's bytes, the flipped one with the engine's value
    std::uint16_t mask;       // bit i set: byte i is compared (relocated bytes are left out)
    unsigned offset;          // the flipped byte within the window
    std::uint8_t replacement; // the mode's value of that byte
};

// A site is usable when its flipped byte is inside the window, compared, and really changes.
constexpr bool valid(const Site& site) {
    return site.offset < window && ((site.mask >> site.offset) & 1u) != 0 &&
           site.bytes[site.offset] != site.replacement;
}

enum class Step {
    keep,   // the byte already holds the wanted value
    write,  // write `value`
    refuse, // the window does not read as the site says (another build, someone else's patch)
};
struct Decision {
    Step step;
    std::uint8_t value;
};

// What to do to bring the site to the wanted state (patched: the mode's value; otherwise the
// engine's), given the window as it reads now. Every compared byte but the flipped one must match;
// the flipped one must hold either of its two values.
constexpr Decision decide(const Site& site, const Bytes& current, bool patched) {
    if (!valid(site))
        return {Step::refuse, 0};
    for (std::size_t i = 0; i < window; ++i)
        if (i != site.offset && ((site.mask >> i) & 1u) != 0 && current[i] != site.bytes[i])
            return {Step::refuse, 0};
    const auto engine = site.bytes[site.offset], now = current[site.offset];
    if (now != engine && now != site.replacement)
        return {Step::refuse, 0};
    const auto wanted = patched ? site.replacement : engine;
    return {now == wanted ? Step::keep : Step::write, wanted};
}
} // namespace isaac::netfix::code_patch
