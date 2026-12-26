"""Watch one local Steam install and stage reviewed source updates outside the checkout."""

import argparse
from datetime import datetime
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time

from audit_game_update import compare, normalized, plus_catalog, reference
from game_patch import ReviewRequired, generate, reviewed_moves
from game_profiles import ROOT, source_profile
from native_image import NativeImage
from testing.game_update import Acceptance

APP = "250900"


def save(path, value):
    temporary = path.with_suffix(".new")
    temporary.write_text(json.dumps(value, indent=2, ensure_ascii=False) + "\n", encoding="utf8")
    temporary.replace(path)


def steam_build(text):
    values = dict(re.findall(r'"([a-zA-Z]+)"\s+"([0-9]+)"', text))
    build = values.get("buildid")
    if values.get("appid") != APP or not build or values.get("StateFlags") != "4":
        return None
    if values.get("TargetBuildID") not in (None, "0", build):
        return None
    for a, b in (("BytesToDownload", "BytesDownloaded"), ("BytesToStage", "BytesStaged")):
        if values.get(a, "0") != values.get(b, "0"):
            return None
    return build


def ready(exe):
    manifest = exe.parents[2] / f"appmanifest_{APP}.acf"
    if not manifest.is_file() or not exe.is_file():
        return None
    build = steam_build(manifest.read_text(encoding="utf8"))
    if not build:
        return None
    st = exe.stat()
    return [build, st.st_size, st.st_mtime_ns]


def running():
    return (
        os.name == "nt"
        and b"isaac-ng.exe"
        in subprocess.check_output(
            ["tasklist.exe", "/FI", "IMAGENAME eq isaac-ng.exe", "/NH"]
        ).lower()
    )


def check_game(raw, profile):
    sys.path.insert(0, str(ROOT / "package"))
    try:
        from install import check_game as check

        check(raw, profile)
    finally:
        sys.path.pop(0)


def snapshot(exe):
    image = NativeImage(exe)
    profile = source_profile()
    check_game(image.data, profile)
    data, refs = normalized(image)
    return {
        "format": 1,
        "baseline": image.describe(),
        "sites": reference(data, refs, *plus_catalog(profile, data)),
    }


def git(root, *args):
    return subprocess.check_output(
        ["git", "-C", str(root), *args], text=True, encoding="utf8"
    ).strip()


def stage(source, run, head, report, image, data):
    # Never run downloaded code, modify the original checkout, or configure a push target.
    reviewed_moves(report["sites"])
    target = run / "candidate"
    git(
        source,
        "clone",
        "--quiet",
        "--no-local",
        "--no-checkout",
        "-c",
        "core.autocrlf=false",
        str(source),
        str(target),
    )
    git(target, "checkout", "--quiet", "--detach", head)
    git(target, "remote", "remove", "origin")
    tag = generate(target, report, image.data, data, check_game)
    git(target, "diff", "--check")
    git(target, "diff", "--binary", "--output=" + str(run / "candidate.patch"))
    build = report["current"]["version_markers"][0]["game_build"]
    (run / "release-draft.md").write_text(
        f"**BUG修复**\n- 适配《以撒的结合：忏悔＋》{build}，修复游戏更新后无法加载联机模组的问题。\n\n请房主和所有队友同步更新。\n",
        encoding="utf8",
    )
    return target, tag


def process(args, key, run, result):
    exe = args.game / "isaac-ng.exe"
    baseline = json.loads((args.state / "baseline.json").read_bytes())
    head = git(ROOT, "rev-parse", "HEAD")
    result["source"] = head
    if git(ROOT, "status", "--porcelain"):
        raise ReviewRequired("Commit the reviewed source in a clean local checkout first")
    image = NativeImage(exe)
    meta = image.describe()
    if ready(exe) != key:
        raise ReviewRequired("Steam changed the installation while reading")
    result["sha256"] = meta["sha256"]
    if args.action == "verify":
        check_game(image.data, source_profile())
        source = ROOT
    else:
        if meta["sha256"] == baseline["baseline"].get("sha256"):
            check_game(image.data, source_profile())
            return "unchanged"
        data, refs = normalized(image)
        report = compare(data, refs, baseline["sites"], 2048)
        report.update(baseline=baseline["baseline"], current=meta)
        save(run / "comparison.json", report)
        result["counts"] = report["counts"]
        if all(v["status"] == "unchanged" for v in report["sites"].values()) and (
            meta["version_markers"] == baseline["baseline"]["version_markers"]
        ):
            check_game(image.data, source_profile())
            return "compatible"
        source, tag = stage(ROOT, run, head, report, image, data)
        result["candidate"] = "v" + tag
    if args.tier == "patch":
        return "candidate-only"
    if ready(exe) != key or running():
        raise ReviewRequired("Game changed or is in use. Retry after closing the game.")
    Acceptance(source, run).execute(
        exe, args.fixtures, full=args.tier == "full", wsl_env=args.wsl_env, port=args.port
    )
    if ready(exe) != key or head != git(ROOT, "rev-parse", "HEAD"):
        raise ReviewRequired("Source or game changed during acceptance")
    if args.action == "verify":
        return "verified-" + args.tier
    return "awaiting-approval" if args.tier == "full" else "smoke-only"


def tick(args):
    exe = args.game / "isaac-ng.exe"
    key = ready(exe)
    if not key or running():
        return "waiting"
    baseline = args.state / "baseline.json"
    seen = args.state / "last.json"
    if args.action == "init":
        if baseline.exists():
            raise FileExistsError("Baseline already exists. Choose a fresh state directory.")
        data = snapshot(exe)
        if key != ready(exe):
            raise ReviewRequired("Installation changed while taking snapshot")
        save(baseline, data)
        return "initialized"
    if args.action == "watch" and seen.exists():
        prior = json.loads(seen.read_bytes())
        if prior["key"] == key and prior["tier"] == args.tier:
            return "already-seen"
    run = Path(
        tempfile.mkdtemp(
            prefix=f"{key[0]}-" + datetime.now().strftime("%Y%m%d-%H%M%S-"), dir=args.state
        )
    )
    result = {"key": key, "tier": args.tier, "directory": str(run)}
    try:
        result["status"] = process(args, key, run, result)
    except ReviewRequired as e:
        result.update(status="needs-review", detail=str(e))
    except (OSError, ValueError, subprocess.CalledProcessError) as e:
        result.update(status="failed", detail=str(e))
    save(run / "result.json", result)
    if args.action != "verify":
        save(seen, result)
    print(json.dumps(result, ensure_ascii=False), flush=True)
    return result["status"]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("init", "once", "watch", "verify"))
    parser.add_argument("--game", type=Path, required=True)
    parser.add_argument("--state", type=Path, required=True)
    parser.add_argument("--tier", choices=("patch", "smoke", "full"), default="patch")
    parser.add_argument(
        "--fixtures", type=Path, help="An accepted protected suite's before/ directory"
    )
    parser.add_argument(
        "--wsl-env", help="Optional absolute Linux path to developer toolchain environment"
    )
    parser.add_argument("--interval", type=int, default=120)
    parser.add_argument("--port", type=int, default=34810)
    args = parser.parse_args()
    args.state = args.state.resolve()
    args.game = args.game.resolve()
    if args.state.is_relative_to(ROOT) or args.state.is_relative_to(args.game):
        parser.error("State belongs outside the source and game directories")
    if args.interval < 10 or not 1024 <= args.port <= 65517:
        parser.error("Invalid polling interval or port")
    if args.tier != "patch" and args.action != "init":
        if not args.fixtures or not args.fixtures.is_dir():
            parser.error("Acceptance requires --fixtures")
        args.fixtures = args.fixtures.resolve()
    if args.action == "verify" and args.tier == "patch":
        parser.error("verify requires --tier smoke or full")
    args.state.mkdir(parents=True, exist_ok=True)
    if args.action != "init" and not (args.state / "baseline.json").is_file():
        parser.error("Use init on a verified supported game first")
    while True:
        status = tick(args)
        if args.action != "watch":
            print(status)
            return {"failed": 1, "needs-review": 2, "waiting": 3}.get(status, 0)
        time.sleep(args.interval)


if __name__ == "__main__":
    sys.exit(main())
