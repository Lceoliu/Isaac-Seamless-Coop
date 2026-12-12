# Agent 自动安装指南（Isaac Seamless Co-op）

> 面向 AI 编程助手（Claude Code、Codex、Cursor、Antigravity 等）的标准化安装说明。严格使用发行包自带的 `install.ps1` 完成部署，禁止绕过安全检查。

## 1. 适用范围与安全红线

- **平台限制**：仅支持 **Windows x86** 版《以撒的结合》（Steam 正版 **Repentance** 或 **Repentance+**）。
- **禁止修改玩家资产**：不得读取、修改或删除游戏存档、Steam 登录凭据，也不得覆盖用户已有的 `isaac-lan/netfix.ini` 配置。
- **禁止手动覆盖 DLL**：严禁直接复制或强行覆盖游戏目录下的 `winmm.dll` / `isaac_lan_probe.dll` 来绕过 `FILE_CONFLICT` 或 `VERSION_CONFLICT`；必须全程通过解压包内的 `install.ps1` 执行状态检查与安装。
- **运行前检查**：安装或卸载前务必确认游戏进程已关闭：
  ```powershell
  Get-Process isaac-ng -ErrorAction SilentlyContinue
  ```
  若进程存在，停止并提示用户先退出游戏，不要强杀。

## 2. 标准安装流程（使用 GitHub Release 离线 ZIP）

1. **获取最新发行 ZIP 与校验文件**
   - 若用户尚未指定本地包路径，查询 GitHub Releases 最新版本：
     `https://api.github.com/repos/Lceoliu/Isaac-Seamless-Coop/releases/latest`
   - 下载 Windows x86 离线压缩包（`Isaac-Seamless-Coop-*-windows-x86.zip`，**不要下载 `-Setup.exe`**）以及同名的 `.zip.sha256` 校验文件。
2. **核对 SHA-256**
   ```powershell
   (Get-FileHash .\Isaac-Seamless-Coop-*.zip -Algorithm SHA256).Hash.ToLowerInvariant()
   Get-Content .\Isaac-Seamless-Coop-*.zip.sha256
   ```
   确认两者哈希完全一致；不一致则中止并重新下载。
3. **完整解压**
   - 解压到干净的临时目录（不要在未解压的压缩包内直接运行脚本）：
     ```powershell
     $tmp = Join-Path $env:TEMP "seamless-coop-install"
     if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force }
     Expand-Archive -Path .\Isaac-Seamless-Coop-*.zip -DestinationPath $tmp -Force
     ```
4. **定位游戏目录与检查当前状态**
   进入解压根目录（包含 `install.ps1` 的那一层目录）：
   ```powershell
   # 自动探测 Steam 中的游戏目录（若失败则询问用户游戏路径）
   $gameDir = powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -Mode Locate

   # 安装前检查状态与冲突
   powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -Mode Status -GameDirectory "$gameDir"
   ```
5. **执行安装并复核**
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -Mode Install -GameDirectory "$gameDir"

   # 复核安装结果与匹配的后端（repentance / repentance_plus）
   powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -Mode Status -GameDirectory "$gameDir"
   ```
   清理临时解压目录 `$tmp` 后，向用户汇报：已安装版本、命中的游戏后端、以及从 Steam 启动游戏后进入 **Online** 菜单的使用提示。

## 3. 常见失败码处理规范

遇到以下任一错误时，**立即停止**并将清晰原因报告给用户，由用户按提示处理（或改用图形化 `-Setup.exe` 安装器）：

| 错误码 / 现象 | Agent 应采取的动作 |
|---|---|
| `FILE_CONFLICT` | 告知用户冲突文件名（通常为其他 `winmm.dll` 加载器，如 Isaac LAN、旧版 Netfix 或 TFT 集成包）；请用户先用原加载器卸载或手动备份冲突文件，**不要代为删除**。 |
| `GAME_RUNNING` | 提醒用户关闭《以撒的结合》后再重试。 |
| `GAME_INCOMPATIBLE` | 报告检测到的游戏版本与清单要求不符，建议用户在 Steam 中验证游戏文件完整性或换用匹配版本的发行包。 |
| `VERSION_CONFLICT` | 游戏目录已有同版本或更高版本；禁止强行降级，告知用户现状即可。 |

## 4. 卸载命令

若用户要求卸载（仅移除 Seamless Coop 自身写入的文件，保留存档）：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -Mode Uninstall -GameDirectory "$gameDir"
```
