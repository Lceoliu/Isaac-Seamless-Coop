#pragma once
// netfix product build (milestone M1). NETFIX_PRODUCT is defined only for the engine targets that
// are shipped and loaded by the game (winmm.dll and isaac_lan_probe.dll, netfix/build.cmake
// netfix_engine). It is a compile-time property, not a switch: no file or setting a player can edit
// turns it back. Every test executable is compiled without it and so keeps upstream's behaviour;
// tests/netfix/product_test.cpp compiles the loader both ways.
//
// What it changes (each at a registered seam):
//   * the loader takes our extension DLL only from the installation, never from the Steam Workshop
//     or the update cache (src/app/extension_loader.cpp, S34/S35): an upstream Isaac LAN release
//     in the Workshop must not replace our build;
//   * no "update available" notice from the same Workshop source (src/app/bootstrap.cpp, S36/S37);
//   * no default feedback endpoint: logs are never uploaded to upstream's server; an endpoint a
//     player writes into config.ini on purpose is still honoured (src/app/bootstrap.cpp, S38);
//   * a missing isaac-lan/netfix.ini is created from netfix/netfix.product.ini (the shipped
//     switches) instead of meaning "everything off" (src/netfix/lua_binding.cpp, our file).
namespace isaac::netfix::product {
#ifdef NETFIX_PRODUCT
inline constexpr bool enabled = true;
#else
inline constexpr bool enabled = false;
#endif
// The loader uses only the installed extension DLL.
inline constexpr bool installedExtensionOnly = enabled;
// Upstream's Workshop update notice and default feedback upload.
inline constexpr bool upstreamUpdates = !enabled;
inline constexpr bool upstreamFeedback = !enabled;
} // namespace isaac::netfix::product
