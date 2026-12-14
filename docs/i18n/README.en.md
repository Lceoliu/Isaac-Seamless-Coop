# Seamless Coop

[简体中文](../../README.md) | English

[![Release](https://img.shields.io/github/v/release/Lceoliu/Isaac-Seamless-Coop?label=Release&color=blue)](https://github.com/Lceoliu/Isaac-Seamless-Coop/releases/latest)
![Platform](https://img.shields.io/badge/Platform-Windows%20x86-informational)
![Game](https://img.shields.io/badge/Game-Repentance%20%2F%20Repentance%2B-success)
[![License](https://img.shields.io/badge/License-PolyForm%20Noncommercial-lightgrey)](../../LICENSE)

A standalone multiplayer platform for *The Binding of Isaac* (Repentance / Repentance+)—split up across rooms with friends out of the box, or build new multiplayer game modes on top of it.

![Figure 1. Host input to submitted frame at 1 px / 4 px, mean ± SD (ms): solo 42.87 ± 8.51 / 100.99 ± 0.42, Isaac LAN 75.71 ± 8.09 / 126.61 ± 8.09, Seamless Coop 43.29 ± 8.40 / 101.86 ± 1.55. Both official modes use a historical two-player buffer model: 143 / 201 without stalls. At 4 px, 1 or 3 extra ticks would give 234 or 301. Steam SDR was not measured. Includes before/after charts for guest input confirmation and host room transitions.](../host-latency.en.svg)

![Table 2. Official Online, Isaac LAN and Seamless Coop support 4, 8 and 10 players. Mod support, same-floor rejoining, Tab portraits and ping, unattended servers, 13-character room codes, automatic IPv4 / IPv6 direct connections, per-player relay and in-game route switching.](../coop-features.en.svg)

## Why This Exists

[![Official Repentance+ Steam Negative](https://img.shields.io/endpoint?url=https://raw.githubusercontent.com/Lceoliu/Isaac-Seamless-Coop/main/docs/badges/repplus-reviews-en.json)](https://store.steampowered.com/app/3353470)

Think official online feels terrible just because of your internet? Not quite—take a look at the baffling netcode Nicalis shipped:

1. **One Dropped Packet, Everyone Freezes**: If even one player drops a packet or falls a frame behind, `MainLoopUpdate` skips `Game::Update`—**the entire lobby freezes or crawls in slow motion waiting on that one player**.
2. **Late Packets Get Dropped**: Input packets older than the current frame are discarded outright, making controls feel delayed or unresponsive.
3. **Built-In "Ice-Skating" Feel**: To mask strict-lockstep stalls, `input_delay` **forces even your own local inputs to queue several frames into the future before taking effect**—so even with zero network stutters, movement feels like skating on ice.
4. **Desync = Instant Lobby Collapse**: It calls itself **"Recovery"**, yet the code has **no state resync or snapshot repair whatsoever**. If anything mismatches—or one side happens to lack that frame's local `FrameState`—it simply **kicks the player** (can't fix the desync, so get rid of the desynced player). In a 2-player game, once only 1 player remains, the survivor gets dumped alone back to a lobby and the run is over.
5. **No Independent Room Exploration**: Lazily reuses single-screen local co-op code and only ever simulates one active room at a time.
6. **Crippled Mod Support**: Entering Online or joining a lobby enforces `OnlineModsCheck`, and the slightest client difference immediately triggers a desync kick, leaving Isaac's core modding ecosystem barely usable.

Built on top of the open-source [Isaac LAN](https://github.com/BMingSY/isaac-lan) project, **Seamless Coop** repackages and polishes standard co-op so combat feel, stability, and setup actually work cleanly:

- **Steam Invites & IP Direct Connect**: Supports Steam friend invites, `+connect_lobby` cold launches, and LAN/WAN IP connections, guarded against official online lobby hijacking and stuck sessions.
- **Single-Player-Like Combat Feel**: Hostile projectiles and non-boss contact hits are judged on the victim's screen with immediate hit feedback before host verification, cutting down unfair lag hits.
- **More Stable Over the Internet, Ready for Dedicated Servers**: Tuned packet pacing and loss recovery keep cross-region sessions smoother; also **supports hosting a 24/7 headless Linux server** that stays invisible without taking up a player slot or hurting host performance (see [platform features](../../netfix/README.md)).
- **Bilingual In-Game UI**: Follows your game language (English / Chinese) with "Continue last server", lobby countdowns, player tags, latency badges, chat, and pause banners (`ui`).
- **Zero-Hassle Windows Setup**: A single-file Setup executable automatically detects your Steam folder and game build, selects the matching Repentance or Repentance+ backend, and handles clean upgrades and uninstalls.
- **Built for New Multiplayer Game Modes**: Ships custom room blueprint placement, extension message channels, and UI hooks so new multiplayer modes (such as auto-chess or PvP variants) can be built on top without rewriting core netcode (see [Mod API](../third-party-mod-integration.md) and [platform features](../../netfix/README.md)).

## Getting Started (Windows)

> **Let Your AI Agent Install It for You**: Paste this prompt to your coding agent (Claude Code, Codex, Cursor, etc.) and it will follow [AGENT_INSTALL.md](../AGENT_INSTALL.md) safely:
>
> ```text
> Read https://raw.githubusercontent.com/Lceoliu/Isaac-Seamless-Coop/main/docs/AGENT_INSTALL.md and follow it to download and install the latest Isaac Seamless Coop release. Do not touch my game saves or Steam credentials, make sure the game is closed first, and check for loader conflicts.
> ```

1. Download the latest `-Setup.exe` from [GitHub Releases](https://github.com/Lceoliu/Isaac-Seamless-Coop/releases/latest) and run it.
   - The home screen locates Steam automatically (or lets you paste a path / browse to `isaac-ng.exe`) and shows the **game build**, **installed platform revision**, and **package revision** side by side.
2. Make sure the game is closed, then click **Install / Repair**.
3. Launch the game through Steam and open **Online** from the main menu. Everyone in the session must use a compatible build.

> [!TIP]
> **Upgrading & Offline ZIPs**
> - To update in place, either run a newer `-Setup.exe` or choose **Select Update Package…** in your existing installer and point it to a trusted release ZIP containing a valid product manifest. Your configuration is preserved and downgrades are blocked. Note that this performs an offline version comparison, not an online GitHub update check; if a new release changes the supported game build or loader ABI, run the new full installer instead.
> - If you prefer the offline ZIP archive, extract all files and run `Install.cmd` or `Uninstall.cmd`. Neither requires administrator rights (as long as the game folder is writable) or internet access.

> [!WARNING]
> **Avoid Stacking Loaders**
> - Do not stack this platform with Isaac LAN's loader—both share `winmm.dll`. Use its original installer to uninstall or back up existing files first instead of overwriting directly.
> - Neither the source repository nor release archives contain game executables, Steam credentials, or save data.

## Documentation

- Troubleshooting & player questions: [FAQ](../faq.md)
- Automated CLI installation guide for AI agents: [AGENT_INSTALL.md](../AGENT_INSTALL.md)
- All 15 runtime feature switches & WAN extensions: [platform features](../../netfix/README.md)
- Source layers & compatibility boundaries: [layers-and-compatibility.md](../layers-and-compatibility.md)
- Full technical reference index: [docs/README.md](../README.md)

<details>
<summary>First-launch configuration example (config.ini)</summary>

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

<details>
<summary>Building from Source</summary>

**Prerequisites (Windows)**: Python 3.11+, CMake, Ninja, 32-bit MinGW-w64 (`i686-w64-mingw32-g++` in `PATH`), Windows PowerShell, .NET Framework 4.5+, and the system C# compiler.

From the repository root:

```powershell
powershell -ExecutionPolicy Bypass -File tools/build_windows_release.ps1
```

Outputs (dual-backend ZIP and single-file Setup) are written to `dist/`. Pass `-OutDir` when rebuilding the same version to a new directory. All third-party dependencies live in-tree, with no dependency on the TFT workspace or local game files; see [PROVENANCE.md](../../PROVENANCE.md) for upstream origins.

</details>

---

Thanks to [Isaac LAN](https://github.com/BMingSY/isaac-lan), [REPENTOGON](https://github.com/TeamREPENTOGON/REPENTOGON) for native hooking and engine integration ideas, and bundled third-party library maintainers (see [PROVENANCE.md](../../PROVENANCE.md)).

[Contributing](../../CONTRIBUTING.md) · [License](../../LICENSE). Selling this mod or modified copies is prohibited.
