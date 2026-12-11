#pragma once
#include "core/netfix/features.h"
#include <cstdint>

namespace isaac::netfix::steam_ice {
// Matches k_nSteamNetworkingConfig_P2P_Transport_ICE_Enable_Private |
// k_nSteamNetworkingConfig_P2P_Transport_ICE_Enable_Public (2 | 4 = 6).
inline constexpr std::int32_t directCandidateMask = 2 | 4;
// Matches k_ESteamNetworkingConfig_P2P_Transport_ICE_Penalty = 0 so Steam selects a faster
// direct ICE route immediately while still keeping Steam SDR as an automatic fallback.
inline constexpr std::int32_t directIcePenaltyMs = 0;

struct Policy {
    bool enabled = false;
    std::int32_t iceEnableMask = 0;
    std::int32_t icePenaltyMs = 0;
};

inline Policy currentPolicy(FeatureMask mask = switches().enabled()) {
    if ((mask & bit(Feature::steamIce)) == 0)
        return {};
    return {true, directCandidateMask, directIcePenaltyMs};
}
} // namespace isaac::netfix::steam_ice
