# Seamless Coop

Standalone multiplayer platform, without TFT gameplay. Close the game and run the [Windows release installer](https://github.com/Lceoliu/Isaac-Seamless-Coop/releases/latest). The home screen automatically locates Steam, or lets you browse to isaac-ng.exe. It shows the game build, installed platform revision and package revision. Install or repair from here; select a trusted local release ZIP or open a newer installer to update in place. Downgrades are blocked. This is an offline version comparison, not a GitHub update check. The installer checks the game build and selects the Repentance or Repentance+ backend. Start through Steam and open Online. All players need compatible builds. Use the same installer to check status or uninstall. Do not stack it with another loader using winmm.dll.

The offline ZIP includes Install.cmd and Uninstall.cmd. Build by running tools/build_windows_release.ps1 with CMake, Ninja, 32-bit MinGW-w64 and Python 3.11+ in PATH, Windows PowerShell and the .NET Framework compiler. Outputs are written to dist/. The source and binary releases contain no game executable or Steam account data. For platform feature switches and docs index, see [platform features](../../netfix/README.md) and [docs/README.md](../README.md).

[Contributing](../../CONTRIBUTING.md) · [License](../../LICENSE). Selling this mod or modified copies is prohibited.
