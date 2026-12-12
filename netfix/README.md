# 平台扩展与开关说明 · Seamless Coop

> 2026-12-11。本仓仅提供独立联机平台与通用扩展底座，**不包含任何 TFT / 自走棋玩法规则**（玩法由兄弟仓库 `tft-isaac` 通过 `platform/` submodule + `overlay/` 叠加构建）。

## 1. 产品配置与版本入口

| 文件 | 作用 |
|---|---|
| [`PRODUCT`](PRODUCT) | 定义发行包名与产品名称（`Seamless Coop`） |
| [`VERSION`](VERSION) | 当前平台扩展修订号（`29`），与平台版本号共同构成完整构建标识 |
| [产品默认配置](netfix.product.ini) | 产品安装器随包默认开启的开关集合；玩家已有 `isaac-lan/seamless-coop.ini` 缺失新键时通过 `withProductDefaults()` 自动补齐，显式写过的值保持不变 |
| [完整开关模板](netfix.example.ini) | 全部 16 个 `[features]` 开关的完整说明与默认值模板（全部默认 `false`） |

## 2. 全部 16 个功能开关（[开关定义](../src/core/netfix/features.h)）

### 2.1 产品随包默认开启（普通合作 + 手感 + 联机保护）

| 开关 | 版本 | 协商范围 | 职责说明 |
|---|---|---|---|
| `channel` | v1 | 协商 | 自有扩展消息通道与能力协商（[消息类型](../src/net/netfix/kinds.h)），其它联机扩展能力的前置依赖 |
| `victim_hits` | v4 | 协商 | 敌方无标志弹幕由受害端画面判定命中、即时藏弹并先播受击表现，再由房主核对与公告范围外弹（`0x20`/`0x21`） |
| `victim_contact` | v1 | 协商 | 非 Boss 敌人身体接触伤害由受害端画面判定、房主核对并保留推挤（`0x24`/`0x25`） |
| `ui` | v1 | 仅本机 | 联机入口（继续上次服务器）、大厅/状态纸条、队友编号、高延迟标、小地图图块染色、聊天与暂停横幅（中/英跟随） |
| `steam_invites` | v1 | 仅本机 | 拦截针对 Isaac LAN 房间（`isaac_lan=room-v1`）的 Steam 邀请/`+connect_lobby`，防止原版官方联机抢大厅 |
| `session_guard` | v1 | 仅本机 | 加入或对局期间作废迟到的官方联机请求，阻止虚空卡死并及时反馈失败/房主离开 |
| `steam_ice` | v1 | 仅本机 | 为 Steam P2P 套接字启用原生 ICE 打洞直连（`Private \| Public`，`ICE_Penalty = 0`），打通后绕过 SDR 中继压低延迟，失败自动回退 SDR；直连会向同房好友暴露 IP，`false` 遵循 Steam 网络设置（并非强制中继）；要避免共享 IP，请在 Steam 中设为从不共享 |

### 2.2 公网传输与专用服务器优化

| 开关 | 版本 | 协商范围 | 职责说明 |
|---|---|---|---|
| `wan_transport` | v1 | 协商 | 公网传输优化（[传输策略](../src/core/netfix/wan_transport.h)）：保留 `IRF\1` 增量头、去重每帧内联 `stable` 依赖、EWMA 抖动自适应 Pacing、丢包率自适应分片 parity、1 MiB UDP 缓冲与批量限流、降低空闲 `applied` 回执频率 |
| `fast_publish` | v1 | 仅本机 | 配合 `dedicated_host`：在 `updateOne()` 后即时 `publishState()`，跳过无头菜单/聊天/ImGui UI 绘制，支持跳过无头渲染和使用空 GL 后端（[实现与环境变量](../src/netfix/headless_gl.cpp)） |
| `dedicated_host` | v2 | 协商 | 无人值守专用房主：座位 0 隐身旁观与免伤、断线重连放回原位、全真人倒下回大厅、未准备倒计时（`0x80`）、服务器名公告（`0x81`） |
| `dedicated_isolation` | v1 | 协商 | 专用服务器客机隔离策略钩子（抑制客机误暂停及孤立会话防护，供上层玩法接入） |

### 2.3 平台通用玩法钩子与开发开关

| 开关 | 版本 | 协商范围 | 职责说明 |
|---|---|---|---|
| `world` | v2 | 协商 | 原生蓝图实例化世界（[世界生成模块](../src/netfix/world)、`0x83`）：按蓝图逐格放房与按模板重置房间（Repentance+ 后端） |
| `mode_hud` | v1 | 协商 | 通用玩法挑战与模式 HUD 接缝（`autochess` 等上层玩法通过覆盖层/补丁接入此能力槽位） |
| `host_half_input` | v1 | 仅本机 | 房主半帧读取当前按键；开启 movement_prediction 时仅在绘制中预览本机主身体的下一半步 |
| `experimental_kinds` | v1 | 仅本机 | 允许 Lua 收发实验消息区间 `0xf0`–`0xfe` |
| `diagnostics` | v1 | 仅本机 | 写本地 JSONL 时序追踪文件 |

## 3. 代码所有权边界

- [规则与策略源码](../src/core/netfix)：纯 C++20 可移植规则与策略头（开关解析、WAN 传输策略、无头宿主性能策略），可离线单测。
- [传输层源码](../src/net/netfix)：扩展消息通道、ENet 链路封装与消息类型注册。
- [平台运行时源码](../src/netfix)：平台内置 Lua 模组、UI/文字渲染、代码补丁与 `headless_gl` 空 GL Hook。
- [`build.cmake`](build.cmake)：平台扩展 C++ 与内置 Lua 目标装配规则；完整上游基线与三方库来源见 [`../PROVENANCE.md`](../PROVENANCE.md)。
