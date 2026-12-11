# Seamless Coop

这是单独发行的联机平台。它提供普通合作、Steam / IP 联机、房间和玩家状态同步、联机菜单及玩法接入点；不包含云顶以撒的商店、经济、选秀或 PvP 规则。

## Windows 安装

1. 从 [GitHub Releases](https://github.com/Lceoliu/Isaac-Seamless-Coop/releases/latest) 下载 Windows x86 安装器（文件名以 `-Setup.exe` 结尾），双击打开。首页自动检测 Steam 目录，显示游戏版本、已装平台版本和包内版本。也可以粘贴目录或点击「浏览…」选择 `isaac-ng.exe`。
2. 关闭游戏，在首页安装或修复。以后可直接打开新版安装器，也可在现有安装器中「选择更新包…」，核对版本后再点更新。仅使用来源可信、带产品版本清单的发布 ZIP；更新保留配置，拒绝降级。这是本地更新，不代表检查过 GitHub 最新版本。如果新版变更了支持的游戏构建或加载器 ABI，请使用新版完整安装器。
3. 同一个 Setup 可检查状态或卸载。不要叠装 Isaac LAN、旧版平台 或集成 TFT 的加载器，它们占用同一个 `winmm.dll`。遇到文件冲突，请用原安装器卸载或备份；不要直接覆盖。
4. 无需管理员权限（游戏目录须可写）或联网下载安装组件。若使用 ZIP，完整解压后执行 `Install.cmd` 或 `Uninstall.cmd`。只分发平台，不包含原版游戏、Steam 账号或存档。

## 从源码构建

Windows：Python 3.11+、CMake、Ninja、32 位 MinGW-w64（`i686-w64-mingw32-g++` 等在 PATH），Windows PowerShell、.NET Framework 4.5+ 和系统 C# 编译器。根目录运行：

```powershell
powershell -ExecutionPolicy Bypass -File tools/build_windows_release.ps1
```

在 `dist/` 得到双后端 ZIP 和单文件安装器。重复同一版本出包时用 `-OutDir` 指定新目录。依赖源码随库提供，不需要 TFT 工作区或开发者的游戏文件。源码分层见 [架构](docs/layers-and-compatibility.md)；平台开关与 WAN / 专用服扩展见 [平台扩展说明](netfix/README.md)；完整技术文档见 [文档索引](docs/README.md)；发行基线和第三方来源见 [PROVENANCE](PROVENANCE.md)。

[贡献指南](CONTRIBUTING.md) · [使用许可](LICENSE)。禁止售卖本 Mod 或其修改版。
