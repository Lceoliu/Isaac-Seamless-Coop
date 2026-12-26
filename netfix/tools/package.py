#!/usr/bin/env python3
"""Package our product build (milestone M1). Does not install or publish.

    python netfix/tools/package.py --build build-win32 --build build-repentance --output DIR

Builds upstream's installer bundle (tools/build_package.py build_bundle, stripped binaries, the
same installer scripts and checks) under our own name, then adds what is ours:

  * name: <package>-v<VERSION>-windows-x86 (netfix/PRODUCT), so it
    never collides with upstream's Isaac-LAN-v<VERSION>-windows-x86;
  * LICENSE and licenses/ come from upstream's bundle unchanged (the PolyForm text with the project
    terms and its "Required Notice:" line); NOTICE-Seamless-Coop.txt says what this is and repeats the
    Required Notice; README-Seamless-Coop.md tells the player what differs from upstream;
  * the shipped switches are not a loose file: the product DLL carries netfix/netfix.product.ini and
    writes it to <game>/isaac-lan/seamless-coop.ini on its first start (src/netfix/lua_binding.cpp),
    because upstream's installers install a fixed, hash-checked file list (package/install.ps1
    InstalledFiles, package/install.py) and a new file there would need seams in both.

The in-game layout is upstream's (winmm.dll, isaac-lan/): only one loader can sit in the game's
winmm.dll, so installing this package replaces an upstream installation and the other way round;
upstream's installer and uninstaller recognise both. Writes <name>/, <name>.zip, <name>.zip.sha256.
"""

import argparse
import hashlib
import json
from pathlib import Path
import re
import sys
import tempfile
from zipfile import ZIP_DEFLATED, ZipFile

CLIENT = Path(__file__).resolve().parents[2]
NETFIX = CLIENT / "netfix"
sys.path.insert(0, str(CLIENT / "tools"))

from build_package import build_bundle  # noqa: E402


def product():
    """The names a player sees, from netfix/PRODUCT (key = value lines, # comments)."""
    values = {}
    for line in (NETFIX / "PRODUCT").read_text(encoding="utf-8").splitlines():
        match = re.fullmatch(r"(\w+) = (.+)", line.strip())
        if match:
            values[match[1]] = match[2]
    missing = {"name", "name_zh", "package"} - values.keys()
    if missing:
        raise ValueError(f"netfix/PRODUCT lacks {', '.join(sorted(missing))}")
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9-]*", values["package"]):
        raise ValueError("netfix/PRODUCT package must be a plain file-name stem")
    return values


def versions():
    upstream = (CLIENT / "VERSION").read_text().strip()
    ours = (NETFIX / "VERSION").read_text().strip()
    if not re.fullmatch(r"\d+\.\d+\.\d+", upstream) or not re.fullmatch(r"[0-9A-Za-z.-]+", ours):
        raise ValueError("VERSION or netfix/VERSION has an unexpected form")
    return upstream, ours


def package_name(names, upstream, ours):
    return f"{names['package']}-v{upstream}-windows-x86"


def required_notice(license_text):
    """The licensor's Required Notice lines (PolyForm: anyone who receives a copy gets them)."""
    lines = [line for line in license_text.splitlines() if line.startswith("Required Notice:")]
    if not lines:
        raise ValueError("LICENSE has no Required Notice line")
    return lines


def notice(names, upstream, ours, license_text):
    return "\n".join(
        [
            names["name"],
            f"Version {upstream}",
            "",
            "A modified version of Isaac LAN (https://github.com/BMingSY/isaac-lan), not made or",
            "endorsed by its authors. Licensed under the same terms: see LICENSE (PolyForm",
            "Noncommercial 1.0.0 with the Isaac LAN project terms). It may not be sold.",
            "",
            *required_notice(license_text),
            "",
        ]
    )


def readme(names, upstream, ours):
    return "\n".join(
        [
            f"# {names['name']}",
            "",
            f"版本 `{upstream}`。这是 Isaac LAN 的修改版，安装、卸载、联机方式与 Isaac LAN 相同",
            "（`Install.cmd`、`Uninstall.cmd`，说明见 README.md）。不同之处：",
            "",
            "- 同一房间的玩家必须都装这个版本；与原版 Isaac LAN 或别的版本互相连不上。",
            "- 不会被 Steam 创意工坊里的 Isaac LAN 更新替换，也不提示原版的更新。",
            "- 反馈命令不会把日志上传到原版作者的服务器。",
            "- 联机菜单左上角显示本版本的名字和版本号。",
            "- 首次启动时在游戏目录的 `isaac-lan/seamless-coop.ini` 写入本版本的开关（受击判定以自己的画面为准等）；",
            "  已有配置优先保留：未创建新配置时仍读取旧版配置文件。",
            "- 安装后游戏目录里的文件与 Isaac LAN 相同（`winmm.dll`、`isaac-lan/`），两者不能同时安装。",
            "",
            "许可见 LICENSE 和 NOTICE-Seamless-Coop.txt。禁止售卖本 Mod 或其修改版。",
            "",
        ]
    )


def build(build_directories, output):
    names = product()
    upstream, ours = versions()
    name = package_name(names, upstream, ours)
    output.mkdir(parents=True, exist_ok=True)
    package = output / name
    archive = output / f"{name}.zip"
    checksum = output / f"{name}.zip.sha256"
    if package.exists() or archive.exists() or checksum.exists():
        raise FileExistsError("Package output already exists; choose a fresh directory")
    with tempfile.TemporaryDirectory(dir=output) as temporary:
        staging = Path(temporary)
        payload = build_bundle(build_directories, staging / name, strip_binaries=True)
        payload["release"] = {
            "product": names["package"],
            "version": upstream,
            "revision": int(ours),
        }
        payload["previous"] = json.loads(
            (CLIENT / "package/previous-release.json").read_text(encoding="utf-8")
        )
        (staging / name / "payload.json").write_text(
            json.dumps(payload, indent=2) + "\n", encoding="utf-8"
        )
        # Source-relative links do not resolve inside an extracted binary distribution.
        source_url = f"https://github.com/Lceoliu/Isaac-Seamless-Coop/blob/v{upstream}/"
        for doc, folder in (("README.md", ""), ("README.en.md", "docs/i18n")):
            filename = staging / name / doc

            def repository_link(match):
                target = (CLIENT / folder / match[1]).resolve().relative_to(CLIENT).as_posix()
                return f"]({source_url}{target})"

            filename.write_text(
                re.sub(
                    r"\]\((?!https?://|#)([^)]+)\)",
                    repository_link,
                    filename.read_text(encoding="utf-8"),
                ),
                encoding="utf-8",
            )
        license_text = (staging / name / "LICENSE").read_text(encoding="utf-8")
        (staging / name / "NOTICE-Seamless-Coop.txt").write_text(
            notice(names, upstream, ours, license_text), encoding="utf-8"
        )
        (staging / name / "README-Seamless-Coop.md").write_text(
            readme(names, upstream, ours), encoding="utf-8"
        )
        packed = staging / archive.name
        with ZipFile(packed, "w", compression=ZIP_DEFLATED, compresslevel=9) as zipped:
            for path in sorted((staging / name).rglob("*"), key=Path.as_posix):
                if path.is_file():
                    zipped.write(path, path.relative_to(staging).as_posix())
        digest = hashlib.sha256(packed.read_bytes()).hexdigest()
        (staging / checksum.name).write_text(f"{digest}  {archive.name}\n", encoding="ascii")
        (staging / name).rename(package)
        packed.rename(archive)
        (staging / checksum.name).rename(checksum)
    return {"name": name, "archive": str(archive), "sha256": digest, "payload": payload}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument(
        "--build", type=Path, action="append", required=True, help="Repeat per backend"
    )
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    print(json.dumps(build(args.build, args.output), indent=2, ensure_ascii=False))
