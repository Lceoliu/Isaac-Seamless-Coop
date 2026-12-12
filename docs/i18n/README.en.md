# Seamless Coop

Standalone multiplayer platform, without TFT gameplay. Close the game and run the [Windows release installer](https://github.com/Lceoliu/Isaac-Seamless-Coop/releases/latest). The home screen automatically locates Steam, or lets you browse to isaac-ng.exe. It shows the game build, installed platform revision and package revision. Install or repair from here; select a trusted local release ZIP or open a newer installer to update in place. Downgrades are blocked. This is an offline version comparison, not a GitHub update check. The installer checks the game build and selects the Repentance or Repentance+ backend. Start through Steam and open Online. All players need compatible builds. Use the same installer to check status or uninstall. Do not stack it with another loader using winmm.dll.

![Figure 1. Host input to submitted frame at 1 px / 4 px, mean ± SD (ms): solo 42.87 ± 8.51 / 100.99 ± 0.42, Isaac LAN 75.71 ± 8.09 / 126.61 ± 8.09, Seamless Coop 43.29 ± 8.40 / 101.86 ± 1.55. Both official modes use a historical two-player buffer model: 143 / 201 without stalls. At 4 px, 1 or 3 extra ticks would give 234 or 301. Steam SDR was not measured.](../host-latency.en.svg)

![Table 2. Official, Isaac LAN and Seamless Coop support up to 4, 8 and 10 players. Mod support and same-floor rejoining are available in both extensions; players can rejoin their original game. Seamless Coop adds Tab portraits and unattended servers.](../coop-features.en.svg)

The offline ZIP includes Install.cmd and Uninstall.cmd. Build by running tools/build_windows_release.ps1 with CMake, Ninja, 32-bit MinGW-w64 and Python 3.11+ in PATH, Windows PowerShell and the .NET Framework compiler. Outputs are written to dist/. The source and binary releases contain no game executable or Steam account data. For platform feature switches and docs index, see [platform features](../../netfix/README.md) and [docs/README.md](../README.md).

<details>
<summary>Default settings</summary>

Edit `isaac-lan/config.ini` after the first launch. Restart the game to apply changes.

```ini
[network]
input_hz = 60

[players]
others_opacity = 100
movement_prediction = true

[logging]
level = INFO

[diagnostics]
performance = false
sample_interval_ms = 1000

[chat]
toggle_key = 192
background_opacity = 70
background_image =
background_color = 231B18
border_color = 79604C
text_color = E8DFCB
```

</details>

[Contributing](../../CONTRIBUTING.md) · [License](../../LICENSE). Selling this mod or modified copies is prohibited.
