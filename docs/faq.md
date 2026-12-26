# 常见问题（FAQ）

**Seamless Coop 安装与升级**：使用 [GitHub Release](https://github.com/Lceoliu/Isaac-Seamless-Coop/releases/latest) 的 Windows 安装器；工坊不分发本平台。反馈请到 [Issues](https://github.com/Lceoliu/Isaac-Seamless-Coop/issues)，不要公开账号信息或完整网络日志。文中有关上游工坊或上游服务的说明不适用于本发行版。

## 安装包里的脚本分别做什么？

完整解压安装包后，Windows 玩家可以按需要双击根目录的 `.cmd` 文件。Linux 和 Steam Deck 玩家在终端运行 `install.py`。

| 玩家运行的脚本 | 用途 |
| --- | --- |
| `Install.cmd` | 在 Windows 上安装或修复 Isaac LAN。按提示选择实际启动的 `isaac-ng.exe`。 |
| `Uninstall.cmd` | 从所选游戏目录卸载 Isaac LAN，保留会话数据和日志。 |
| `Diagnose-Startup.cmd` | 游戏中缺少局域网入口时，检查当前进程或录制下一次启动，自动打开带处理办法的中文报告。 |
| `Analyze-Startup-Trace.cmd` | 重读已保存的启动录制。双击分析本机最近一次录制，把指定的 `startup.pml` 拖到脚本上可分析那一份。 |
| `Collect-Steam-Logs.cmd` | Steam 邀请、建房、加入或连接异常时，收集本机联机日志，在 Windows「下载」目录生成可反馈的 ZIP。 |
| `install.py` | 在 Linux／Steam Deck 上为 Proton 版安装、卸载或查询状态。用 `--game-directory` 指定游戏目录，`--mode` 可选 `Install`、`Uninstall` 或 `Status`。 |

下列 PowerShell 脚本由上述 Windows 入口自动调用。

| 自动调用的脚本 | 用途 |
| --- | --- |
| `install.ps1` | 执行 Windows 安装和卸载，核对游戏目录、安装记录及文件归属。 |
| `collect_steam_logs.ps1` | 读取近期启动及联机日志，整理 Steam 连接事件与线路采样并生成反馈 ZIP。 |
| `startup-diagnostics/Capture.ps1` | 调度当前进程检查、启动录制或已有录制回放，保存并打开报告。 |
| `startup-diagnostics/Report.ps1` | 汇总游戏进程、模块路径、Windows 事件和启动日志，生成中文报告。 |
| `startup-diagnostics/Findings.ps1` | 核对安装文件、进程策略、DLL 访问顺序和菜单错误，给出诊断结论及处理办法。 |
| `startup-diagnostics/ReplayFacts.ps1` | 随录制保存进程快照，回放时核对录制标记、游戏路径、PID 和启动时间。 |

## 以撒更新后只进了原版，怎么办？

Windows 版 Seamless Coop 在加载联机后端前核对游戏版本和原生入口。对不上时，本次不加载联机模块，游戏照常启动；不需要删除文件、回退 Steam 游戏或禁用其他 Mod。提示中选「是」打开[正式发布页](https://github.com/Lceoliu/Isaac-Seamless-Coop/releases/latest)，选「否」后不再为同一游戏文件和加载器版本重复提醒。正常启动不联网查更新。

退出游戏，打开 Seamless Coop 安装器，核对游戏目录，点击**在线更新**。它只从 GitHub 正式版获取更新，在写入前核对发布包、产品、版本和游戏兼容性。还没有兼容版本或下载失败时，继续玩原版即可。房主和队友更新到同一版本后再联机。

如果旧安装器没有这个按钮，请先从正式发布页下载新版 Setup。旧加载器仍然报错退出时，可先用对应安装器卸载联机组件，保留配置和存档。其他启动错误（例如安装不完整或初始化中途出错）仍须按错误提示处理。

## Q：安装或卸载报错怎么办？

A：脚本会输出 `Seamless Coop [错误类别]`、具体原因和 `Next step` 处理建议。按错误类别处理：

| 错误类别 | 处理方法 |
| --- | --- |
| `GAME_PATH` | Windows 下安装和卸载都选择 `isaac-ng.exe`。检测到 Steam 中的以撒后，脚本会打开对应目录并预填文件名。也可以手动浏览。若游戏程序已移走，卸载时可在原目录直接点「打开」。 |
| `PACKAGE_INVALID` | 将完整发布 ZIP 重新解压到一个新目录，不混用不同版本的文件。缺文件时检查安全软件的隔离记录。 |
| `GAME_INCOMPATIBLE` | 核对 Windows 游戏版本为忏悔 `1.7.9b.J835` 或忏悔＋ `1.9.7.22.J527`。必要时通过 Steam 验证游戏文件。Linux／Steam Deck 使用 Proton 版。 |
| `CHECKER_FAILED` | 游戏检查程序未正常运行。确认安装包已完整解压，检查安全软件的拦截记录；仍失败时保留完整报错。 |
| `GAME_RUNNING`、`FILE_IN_USE` | 退出游戏以及占用报错文件的程序，等待进程退出后重试。 |
| `FILE_EXISTS` | Windows 在替换被占用的文件时也可能返回「文件已存在」。先关闭占用程序后重试；仍失败时保留完整报错，不要手动删除目标文件来绕过检查。 |
| `PERMISSION_DENIED` | 先关闭占用报错文件的程序，再检查目录写入权限和安全软件拦截。Windows 仅在目录权限确有要求时以管理员身份重试；Linux 使用 Steam 游戏库所属账户。 |
| `DISK_FULL`、`IO_ERROR` | 检查报错路径、游戏所在磁盘的剩余空间及读写状态，再重试。 |
| `FILE_CONFLICT` | 检查报错路径。若另一扩展占用共享的 `winmm.dll`，先用该扩展自己的方式处理，再安装 Isaac LAN。 |
| `INSTALLATION_INVALID` | 检查报错路径是否为普通文件或目录。如果标记和记录都已损坏，从同一安装备份恢复其中一份有效记录后重试。 |
| `ROLLBACK_FAILED` | 暂勿启动游戏。保留报错指向的 `.isaac-lan-transaction-*` 恢复目录，按其中 `recovery.json` 的 `path` 与 `backup` 对照恢复旧文件；`backup` 为 `null` 表示操作前该文件不存在。不能确认时保留目录并提供完整报错。 |

重新运行安装可以认领与包内完全相同的手动安装、补回缺失的 DLL，也能用有效标记或记录修复另一项。已是当前版本可直接退出。有改动的 Isaac LAN 专用文件在修复前备份到输出所列的 `.isaac-lan-transaction-*` 目录。

卸载优先按游戏目录的安装记录清理。记录缺失时，用包内的 SHA-256 清单识别手动复制的 DLL。即使缺少安装包里的 DLL 和检查程序，或已从游戏目录移走 `isaac-ng.exe`，也能卸载。卸载会跳过已删除的文件，列出并保留无法确认归属的文件，保留会话数据和日志。重复运行可正常结束。安装或卸载写入失败时会逐个恢复旧文件，恢复失败时保留全部备份。

## ARM64 设备使用 Proton 时，装好 Mod 后启动黑屏怎么办？

在安卓 **DroidDeck** 上，如果游戏停在 Steam 标志或退回游戏库，打开 DroidDeck 中《以撒的结合》的启动设置，选择「组件 → FEX 预设 → 稳定性（Stability）」。使用「性能 + TSO」预设时，即使在 Steam 启动项中设置了 `STEAM_FEX_MULTIBLOCK=0`，多基本块翻译仍会开启。[DroidDeck 的 FEX 预设](https://github.com/Droid-Deck/DroidDeck/blob/ed763ecb9b1c3f1c7183acb1c6594eb1c429b84c/app/src/main/java/com/droiddeck/launcher/core/FexPreset.kt#L14-L18)

选好「稳定性」后，在 Steam 库中打开本游戏的「属性 → 通用 → 启动选项」，填入下面这行以加载 Isaac LAN。

```text
WINEDLLOVERRIDES="winmm=n,b" %command%
```

在其他使用 FEX 的 ARM64 Proton 环境中，用下面这行启动游戏，同时关闭多基本块翻译并加载 Isaac LAN。

```text
STEAM_FEX_MULTIBLOCK=0 WINEDLLOVERRIDES="winmm=n,b" %command%
```

## 如何用房间码联机？

房主进入「Online → 房间码联机 → 创建房间码」，在大厅选择「复制房间码」，私下发给队友。队友选「输入或粘贴房间码」，也可以选「手柄输入房间码」，用方向键选字母和数字，确认第 13 位后再选「加入」。输入时忽略大小写、空格和连字符。

房间码只用于直连，同房玩家会共享 IP。失败时可「重试此码」或「修改房间码」；提示失效时向房主索取新码。无法直连时改用 Steam 好友房。房主确认「解散房间」后，其他玩家也会离开。

## 怎么切换语言或移除收藏？

在「Online → 更多与设置」切换「跟随游戏／中文／English」，大厅和局内提示一同切换。「跟随游戏」在中文游戏中使用中文，其他语言使用英文。在「常驻服务器」右栏选中已收藏的服务器，按 `Q`、手柄右肩键或点击「移除收藏」，再选择「移除」。

## 如何邀请 Steam 好友，遇到问题怎么收集日志？

双方安装相同构建的 Seamless Coop 并从 Steam 启动游戏。房主选好存档，进入「Online → 和好友一起玩 → 创建好友房间」，在大厅「Steam 房间 → 邀请 Steam 好友」选择好友。房主也可以在这里把可见性改为公开，让客机从右栏「可加入房间」选择。列表优先显示好友和有空位的房间，再按估算延迟排序；未取得估算的房间显示「测速中」。列表刷新时，选中项会跟随原房间移动。

能进入联机大厅时，可以在聊天中输入 `/feedback 问题描述`。如果进不了大厅，或需要比对双方的连接，房主和客机可分别双击解压目录里的 `Collect-Steam-Logs.cmd`，从各自的 Windows「下载」目录取出 `Isaac-LAN-Steam-Logs-*.zip`。把两份 ZIP 发给作者时，注明谁是房主、问题发生的大致时间和卡在哪一步。使用加速器时也注明哪一端开启了加速。

## Q：Windows 上装好了 Isaac LAN，游戏里却找不到局域网联机入口怎么办？

A：退出游戏，在 Steam 库中右键《以撒的结合》，选择「管理 → 浏览本地文件」。

1. 找到 `isaac-ng.exe`，查看同一目录下有没有 `winmm.dll`。如果缺少，重新运行安装包里的 `Install.cmd`，选择这里的 `isaac-ng.exe`。
2. 右键 `isaac-ng.exe`，打开「属性 → 兼容性」，检查 **「禁用全屏优化」**，再打开「更改所有用户的设置」检查同一项。在哪一处已勾选，就在哪一处取消勾选并保存。
3. 在 Steam 客户端左上角选择「Steam → 退出」，等客户端完全关闭后重新打开 Steam。也可以直接重启电脑。

从 Steam 库启动游戏，选择存档后打开「Online → 常驻服务器」。局域网房主选择「本地建房」，队友选择「输入地址直连」。

如果仍找不到入口，双击解压目录里的 **`Diagnose-Startup.cmd`**。游戏已停在菜单时，工具会直接检查这次启动。要查明 Windows 如何选择 `winmm.dll`，先退出游戏再双击，按窗口提示允许微软 Process Monitor 录制，然后从 Steam 启动游戏并停在缺少入口的菜单。首次录制需要联网下载微软工具，录制约 90 秒。

打开的中文报告会列出结果、依据和处理办法。同时看到游戏目录和系统目录的 `winmm.dll`，以及联机主体 `isaac_lan_probe.dll`，是正常的加载结果。需要反馈时可发送 `诊断报告.txt`。要重读本机上次录制，双击 **`Analyze-Startup-Trace.cmd`**，也可以把已有的 `startup.pml` 拖到这个入口上。

## Q：切换忏悔和忏悔＋需要重装吗？

A：通用安装包一次装好两版。在 Steam 启用或禁用忏悔＋，等下载完成后重启游戏，加载器会根据当前游戏自动选择对应的联机扩展。

如果 Steam 更新游戏后启动时提示 `code 13`，请核对该游戏补丁是否已有联机适配。已通过完整安装包启用跨补丁更新的玩家，等待 Steam 下载本 Mod 的适配更新后重启游戏即可。使用旧加载器或通过安装包手动接收更新的玩家，可在关闭游戏后用对应的新版完整安装包覆盖安装。

## Q：主客机进度不一致，能一起玩吗？

A：可以。局内路线和道具解锁以房主为准，选角和挑战资格按各自存档判断。

## Q：联机能解锁成就吗？

A：能保留本局新增的游戏内解锁，房主开局前已有的不会补给客机。扩展不主动补发 Steam 成就。

## Q：会覆盖个人进度或单人存档吗？

A：保留原有解锁，计数只合并本局变化；单人 Continue 与联机存档分开管理。

## Q：联机挑战会给原版挑战奖励吗？

A：不会。

## Q：能保存续玩吗？

A：可以。全员更新到同一版 Isaac LAN 后也能续玩。原房主使用原存档栏，全员用原来的联机方式回到大厅，准备后选择「继续上次联机」。忏悔和忏悔＋的联机存档各自使用对应的游戏版本。有玩家身份记录的存档允许队友按任意顺序加入，各自取回原角色、道具和进度。Steam 使用原账号，局域网使用各端原来的 `isaac-lan/player-id.txt`。没有身份记录的旧存档仍需按原顺序加入。临时挑战不能续玩。

## Q：客机掉线能重连吗？

客机意外断线后会自动重连一次。房主仍在这局游戏时，重连成功会恢复原角色并回到房主当前房间。

- **Steam 联机**中，客机从暂停菜单退出对局后，可以在「Steam 联机」页选「重连游戏」。如果已离开房间或关掉游戏，房主可以在原对局中按 `Shift+Tab` 打开 Steam 好友列表，找到这名队友并选择「邀请加入游戏」。队友用原 Steam 账号接受邀请即可重连。如果游戏因此启动，先选择存档栏。进行中的对局只接受原玩家。房主保存退出后，原队伍也可以重新建房并选择「继续上次联机」。
- **局域网联机**：使用原房主的地址和端口重连，保留原来的 `player-id.txt`。

## Q：能中途加新人或更换房主吗？

A：暂不支持。

## Q：能分开探索吗？

A：可以同层分房探索，换层时全队一起走。

## Q：Mod 必须一样吗？

A：内容 Mod 需各端一致；已适配的界面 Mod 可各自安装，见[兼容清单](https://github.com/Lceoliu/Isaac-Seamless-Coop/blob/main/docs/mod-compatibility.md)。

## Q：连不上怎么办？

A：全员确认游戏版本和 Isaac LAN 构建一致，更新后重启游戏。使用「Steam 联机」时，确认双方都已登录 Steam，再接受邀请或刷新公开房间列表。使用「局域网联机」时，核对房主地址、端口（默认 UDP 29506）和防火墙。通过公网 IPv4 直连时，如果房主在路由器后，还需检查该 UDP 端口的转发设置。
