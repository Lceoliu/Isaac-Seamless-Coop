# Seamless Coop

简体中文 | [English](docs/i18n/README.en.md)

[![Release](https://img.shields.io/github/v/release/Lceoliu/Isaac-Seamless-Coop?label=Release&color=blue)](https://github.com/Lceoliu/Isaac-Seamless-Coop/releases/latest)
![Platform](https://img.shields.io/badge/Platform-Windows%20x86-informational)
![Game](https://img.shields.io/badge/Game-Repentance%20%2F%20Repentance%2B-success)
[![License](https://img.shields.io/badge/License-PolyForm%20Noncommercial-lightgrey)](LICENSE)

为《以撒的结合》（Repentance / Repentance+）打造的独立联机平台，支持直接和朋友跨房刷图，支持基于联机模式二次开发。

![图 1：房主输入到画面提交，移动 1 px / 4 px 的均值 ± 标准差（ms）。单机 42.87 ± 8.51 / 100.99 ± 0.42，Isaac LAN 75.71 ± 8.09 / 126.61 ± 8.09，Seamless Coop 43.29 ± 8.40 / 101.86 ± 1.55。两组官方联机按旧版双人缓冲估算为 143 / 201，不含额外等待；4 px 若多等 1 帧或 3 帧则约为 234 或 301。Steam SDR 未实测。另附 Seamless Coop 优化前后的客机操作确认与房主换房耗时柱状图。](docs/host-latency.svg)

![表 2：官方联机、Isaac LAN、Seamless Coop 最多支持 4、8、10 人。后两者支持 Mod 和同层重连。Seamless Coop 另有 Tab 头像与延迟、无人值守服务器、13 位房间码加入、IPv4 / IPv6 自动直连、按玩家中继和不退房切换线路。](docs/coop-features.svg)

## 为什么做这个平台

[![官方 Repentance+ Steam 差评率](https://img.shields.io/endpoint?url=https://raw.githubusercontent.com/Lceoliu/Isaac-Seamless-Coop/main/docs/badges/repplus-reviews.json)](https://store.steampowered.com/app/3353470)

你以为联机体验差只是因为你的网络慢？并不是，让我们品鉴一下 N 社端出来的神秘[小蓝人](https://isaac.huijiwiki.com/wiki/%3F%3F%3F)代码：

1. **一人丢包，全队罚站**：只要有任意一个人丢包或慢了一帧，`MainLoopUpdate` 直接跳过 `Game::Update`，**全队原地冻住 / 慢动作干等这一个人**。
2. **不接受迟到包**：收到比当前帧旧的输入包直接丢弃，所以按键后可能要等很久才能有反应。
3. **「溜冰手感」**：为了掩盖严格锁步的卡顿，它用 `input_delay`**强行把你自己本地的按键也排到未来若干帧才执行**。结果就是即使完全不卡，手感也自带延迟溜冰。
4. **Desync 直接全队掉线**：看似有“**Recovery（恢复）**”，实则代码里**没有任何状态重传或快照修复**，只要对不上，或者某端刚好没找到那一帧的本地 FrameState，**直接把人踢掉**（解决不了不同步，就解决不同步的人）。两人局踢完人后，只要场上只剩 1 个人，就会把剩下的人单独扔回大厅，直接炸房。
5. **完全不能分房刷图**：无脑套用单机同屏合作的旧代码，永远只模拟一张当前房间。
6. **滚木 Mod 支持**：进入 Online 菜单和加入房间前都要过 `OnlineModsCheck`，一点客户端差异就会立刻触发 Desync 踢人，社区最核心的 Mod 生态几乎残废。

**Seamless Coop** 在开源项目 [Isaac LAN](https://github.com/BMingSY/isaac-lan) 的基础上做了重新打包与实战打磨，重点把普通合作的手感、稳定性和安装体验优化好：

- **Steam 邀请与 IP 直连**：支持好友邀请、`+connect_lobby` 冷启动以及局域网 / 公网 IP 直连，内建防抢房与会话保护，告别进错原版大厅或虚空卡死。
- **贴近单机的战斗手感**：敌方弹幕与非 Boss 接触伤害默认由受害端画面判定并即时播放受击表现，再交由房主核对，显著减少高延迟下的冤枉受击。
- **跨网联机更稳，支持自建常驻服**：针对跨地域联机常见的卡顿和丢包做了发包与纠错优化，弱网下更跟手；也**支持直接丢到 Linux 服务器上 24 小时挂机开房**，服务器自己隐身旁观，不占玩家位、不拖慢性能（详见 [平台扩展说明](netfix/README.md)）。
- **中英文联机界面**：随游戏语言自动切换，提供「继续上次服务器」、大厅倒计时、队友序号与高延迟提示、聊天与暂停横幅（`ui`）。
- **开箱即用的安装器**：单文件图形化 Setup 自动识别 Steam 路径与游戏版本，按需匹配 Repentance 或 Repentance+ 后端，支持本地升级和一键卸载。
- **支持开发新的联机玩法**：自带独立的自定义房间生成、扩展通信通道和界面接口，想基于它做自走棋、对抗等新联机玩法时，不用从头重写底层同步（参考 [Mod API](docs/third-party-mod-integration.md) 与 [平台扩展说明](netfix/README.md)）。

## 快速开始（Windows 玩家）

> **懒得手动装？直接发给 AI 助手代劳**：复制下面这段话给你的 Agent（Claude Code / Codex / Cursor 等），它会按 [Agent 安装指南](docs/AGENT_INSTALL.md) 自动完成检查和安装：
>
> ```text
> 请先阅读 https://raw.githubusercontent.com/Lceoliu/Isaac-Seamless-Coop/main/docs/AGENT_INSTALL.md ，按里面的步骤帮我下载并安装最新版 Isaac Seamless Coop。不要动我的游戏存档和 Steam 账号，先确认游戏已经关闭，并检查有没有旧加载器冲突。
> ```

1. 前往 [GitHub Releases](https://github.com/Lceoliu/Isaac-Seamless-Coop/releases/latest) 下载最新的 Windows x86 安装器（文件名以 `-Setup.exe` 结尾），双击打开。
   - 首页会自动检测 Steam 安装目录，并对照显示**当前游戏版本**、**已装平台版本**与**安装包版本**；如有需要也可直接粘贴路径或点击「浏览…」选中 `isaac-ng.exe`。
2. 确认关闭游戏后，点击「安装 / 修复」。
3. 通过 Steam 正常启动游戏，打开主菜单 **Online** 即可创建或加入房间（联机玩家请保持同一构建版本）。

> [!TIP]
> **升级与离线 ZIP 说明**
> - 后续更新时，可直接运行新版 `-Setup.exe`，或在现有安装器中点击「选择更新包…」导入来源可信、带有产品版本清单的发布 ZIP，核对版本后原地更新（保留已有配置、拒绝降级；此过程为本地离线版本比对，不代表联网检查过 GitHub 最新版；若新版调整了支持的游戏构建或加载器 ABI，请使用新版完整安装器）。
> - 使用离线 ZIP 时，完整解压后运行 `Install.cmd` 或 `Uninstall.cmd` 即可。全程无需管理员权限（只需游戏目录可写），也不需要额外联网下载组件。

> [!WARNING]
> **避免加载器冲突**
> - 请勿与 Isaac LAN 的加载器混装——它们都会占用同一个 `winmm.dll`。若目录内已有其他版本，请先通过原安装器卸载或手动备份后再安装，不要直接覆盖。
> - 本仓库与所有发行包均不附带游戏本体、Steam 账号或存档文件。

## 进阶文档

- 常见问题与联机排查：[FAQ](docs/faq.md)
- AI 助手自动安装说明：[Agent 安装指南](docs/AGENT_INSTALL.md)
- 全部 15 个功能开关与扩展机制：[平台扩展与开关说明](netfix/README.md)
- 代码目录分工与兼容边界：[架构与分层说明](docs/layers-and-compatibility.md)
- 完整同步协议、Mod API 与开发文档：[文档索引](docs/README.md)

<details>
<summary>首次启动配置示例（config.ini）</summary>

首次启动后，可编辑 `isaac-lan/config.ini`。修改后重启游戏生效。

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
<summary>从源码构建（面向开发者）</summary>

**环境要求（Windows）**：Python 3.11+、CMake、Ninja、32 位 MinGW-w64（`i686-w64-mingw32-g++` 等已在 `PATH`）、Windows PowerShell、.NET Framework 4.5+ 与系统 C# 编译器。

在仓库根目录执行：

```powershell
powershell -ExecutionPolicy Bypass -File tools/build_windows_release.ps1
```

产物将输出至 `dist/`（含双后端离线 ZIP 与单文件 `-Setup.exe`）。如需用同一版本号重新出包，可通过 `-OutDir` 指定新的输出目录。所有依赖源码均随库提供，不依赖 TFT 工作区或本机游戏目录；发行基线与第三方许可来源见 [PROVENANCE.md](PROVENANCE.md)。

</details>

---

感谢上游项目 [Isaac LAN](https://github.com/BMingSY/isaac-lan)、启发原生 Hook 与引擎集成思路的 [REPENTOGON](https://github.com/TeamREPENTOGON/REPENTOGON)，以及内置第三方库维护者（详见 [PROVENANCE.md](PROVENANCE.md)）。

[贡献指南](CONTRIBUTING.md) · [使用许可](LICENSE)。禁止售卖本 Mod 或其修改版。
