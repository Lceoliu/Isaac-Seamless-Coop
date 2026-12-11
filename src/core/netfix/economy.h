#pragma once

// netfix autochess economy (docs/mode/PATCH_NATIVE.md item 1): every player keeps their own coins,
// bombs and keys. Native co-op keeps one count per player object and makes the team share them
// only by broadcast: Player::SyncResources copies the source player's counts to every other player
// for the bits of its mask. Upstream widens that broadcast to every occupied room
// (the common backend's rooms.cpp, syncResources). When the challenge definition asks for
// personal resources (runtime::personalResources), the hook forwards only the bits that are not
// co-op resources, so purchases, machines, pickups and income stay with the player they touch.
namespace isaac::netfix::economy {
// The bits of Player::SyncResources that native co-op copies to every player: coins (0x1), the
// two other counts (0x2, 0x4: bombs and keys), the two golden flags (0x8, 0x10) and a capacity
// correction (0x40). Upstream's syncResources uses the same value.
inline constexpr unsigned coopResourceBits = 0x5f;

// The part of a broadcast mask that still goes to the original room audience.
constexpr unsigned personalMask(unsigned mask) {
    return mask & ~coopResourceBits;
}

// Calls sync(player, rest) with the non-resource rest of mask, or not at all when nothing is left.
template <class Sync, class Player> void forward(Sync sync, Player player, unsigned mask) {
    if (const auto rest = personalMask(mask))
        sync(player, rest);
}
} // namespace isaac::netfix::economy
