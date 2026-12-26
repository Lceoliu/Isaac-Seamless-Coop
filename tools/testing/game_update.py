"""Local-only acceptance for a staged Repentance+ update; never publishes."""

import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

from game_profiles import build_profile, profile_directory

PYTHON = [sys.executable, "-B"]
ENGINE = Path("out/windows-repentance_plus")


def verify_suite(directory):
    report = json.loads((directory / "report.json").read_bytes())
    result = json.loads((directory / "engine/result.json").read_bytes())
    if not (
        report["passed"] and report["restored"] and result["scenario_pass"] and result["clean_exit"]
    ):
        raise ValueError(f"Scenario or profile restoration failed: {directory}")
    for role in ("host", "client"):
        heap = result["heap_watch"][role]
        if result["process_exit"][role]["exit_code"] or heap["exit_code"] or heap["dump_count"]:
            raise ValueError(f"Abnormal {role} exit: {directory}")


class Acceptance:
    def __init__(self, source, evidence):
        self.source = source
        self.evidence = evidence

    def run(self, name, *argv):
        args = [str(a) for a in argv]
        print(f"Running {name}", flush=True)
        record = {"cwd": str(self.source), "cmd": args}
        with (
            (self.evidence / (name + ".log")).open("xb") as out,
            (self.evidence / (name + ".stderr")).open("xb") as err,
        ):
            p = subprocess.run(args, cwd=self.source, stdout=out, stderr=err)
        record["exit"] = p.returncode
        (self.evidence / (name + ".cmd.json")).write_text(json.dumps(record, indent=2))
        p.check_returncode()

    def offline(self, wsl_env):
        build = self.evidence / "native"
        self.run(
            "configure",
            "cmake",
            "-S",
            ".",
            "-B",
            build,
            "-G",
            "Ninja",
            "-DCMAKE_TOOLCHAIN_FILE=cmake/mingw-x86.cmake",
            "-DCMAKE_BUILD_TYPE=Release",
            "-DISAAC_LAN_BUILD_ENGINE=ON",
            "-DISAAC_LAN_BACKEND=repentance_plus",
            "-DBUILD_TESTING=ON",
        )
        self.run("native-build", "cmake", "--build", build, "--parallel", "4")
        self.run(
            "native-tests",
            "ctest",
            "--test-dir",
            build,
            "--no-tests=error",
            "--parallel",
            "4",
            "--output-on-failure",
            "--output-junit",
            self.evidence / "native.xml",
        )
        self.run("installer", *PYTHON, "-m", "pytest", "-q", "tests/test_windows_installer.py")
        self.run(
            "powershell", "pwsh", "-NoProfile", "-File", "tools/format_powershell.ps1", "-Check"
        )
        # cwd is the staged source. The optional, developer-supplied environment sets PATH only.
        self.run(
            "offline",
            "wsl.exe",
            "--exec",
            "bash",
            "-ec",
            'root="$PWD"; evidence=$(wslpath -u "$2"); if [ -n "$1" ]; then source "$1"; fi; '
            'cd "$root"; python3 tools/test.py --profile full --jobs 2 '
            '--build-dir "$evidence/core" --report-dir "$evidence/full-report"',
            "accept",
            wsl_env or "",
            self.evidence,
        )
        report = json.loads((self.evidence / "full-report/summary.json").read_bytes())
        if not report["passed"] or report["profile"] != "full":
            raise ValueError("Offline acceptance failed")

    def prepare(self, exe, fixtures, role):
        build = self.source / ENGINE
        # lab_window.ps1 only controls direct children of this dedicated directory.
        lab = Path("D:/isaac-lan-lab") / f"sc-{self.evidence.name}-{role}"
        if not lab.parent.is_dir() or lab.parent.is_symlink():
            raise ValueError("Use the dedicated D:/isaac-lan-lab directory")
        game = exe.parent
        self.run(
            "prepare-" + role,
            *PYTHON,
            "tools/prepare_lab.py",
            "--game",
            game,
            "--build",
            build,
            "--lab",
            lab,
        )
        # Only withhold the copied, installer-owned loader. Never replace a third-party DLL.
        loader = lab / "game/winmm.dll"
        if loader.exists() and not (lab / "game/.isaac-lan-loader").exists():
            installed = json.loads((game / "isaac-lan/installation.json").read_bytes())
            if (
                installed["release"]["product"] != "Isaac-Seamless-Coop"
                or hashlib.sha256(loader.read_bytes()).hexdigest()
                != installed["files"]["winmm.dll"]
            ):
                raise ValueError("Unowned multimedia DLL; prepare a clean game directory")
            loader.rename(lab / "original-loader.dll")
        if hashlib.sha256((lab / "game/isaac-ng.exe").read_bytes()).digest() != self.image_hash:
            raise ValueError("Game changed during lab preparation")
        # A blank Workshop directory triggers a Steam refresh mid-run. Freeze only the
        # disabled, subscribed copies in this disposable instance, never the live mods.
        workshop = game.parents[1] / "workshop/content/250900"
        for mod in (lab / "game/mods").iterdir():
            item = mod.name.rpartition("_")[2]
            if item.isdecimal() and (mod / "disable.it").is_file():
                cached = workshop / item
                if not (cached / "metadata.xml").is_file():
                    raise ValueError(f"Finish the Steam Workshop download first: {item}")
                shutil.copytree(cached, mod, dirs_exist_ok=True)
                (mod / "disable.it").touch()
        save = profile_directory(lab)
        seed = fixtures / role / save.relative_to(lab)
        # Preserve the generated offline options, especially SteamCloud=0.
        for n in (1, 2, 3):
            name = f"persistentgamedata{n}.dat"
            shutil.copy2(seed / name, save / name)
        return lab

    def execute(self, exe, fixtures, *, full, wsl_env=None, port=34810):
        if os.name != "nt":
            raise ValueError("The local game worker requires Windows")
        self.image_hash = hashlib.sha256(exe.read_bytes()).digest()
        if full:
            self.offline(wsl_env)
        dist = self.evidence / "dist"
        self.run(
            "package",
            "pwsh",
            "-NoProfile",
            "-File",
            "tools/build_windows_release.ps1",
            "-OutDir",
            dist,
        )
        tag = "v" + (self.source / "VERSION").read_text().strip()
        package = dist / f"Isaac-Seamless-Coop-{tag}-windows-x86"
        self.run(
            "check",
            *PYTHON,
            "tools/check_release.py",
            str(package) + ".zip",
            "--tag",
            tag,
            "--require-stripped",
        )
        build = self.source / ENGINE
        self.run(
            "lab-tools",
            "cmake",
            "--build",
            build,
            "--parallel",
            "4",
            "--target",
            "isaac_lan_lab",
            "isaac_lan_heap_watch",
        )
        if build_profile(build)["backend"] != "repentance_plus":
            raise ValueError("Expected Repentance+")
        host, client = [self.prepare(exe, fixtures, role) for role in ("host", "client")]
        suites = [("basic", "run_release_acceptance", ["--package", package, "--record"])]
        if full:
            suites.extend(
                [
                    (
                        "special",
                        "run_special_routes",
                        [
                            "--case",
                            "knife",
                            "--case",
                            "hornfel",
                            "--case",
                            "greed",
                            "--case",
                            "greedier",
                            "--record",
                        ],
                    ),
                    ("endings", "run_endings", ["--first-floor"]),
                ]
            )
        else:
            suites[0][2].extend(["--cases", "smoke"])
        for index, (name, script, options) in enumerate(suites):
            path = self.evidence / name
            self.run(
                name,
                *PYTHON,
                "tools/" + script + ".py",
                *options,
                "--host",
                host,
                "--client",
                client,
                "--build",
                build,
                "--output",
                path,
                "--port",
                port + index * 8,
                "--heap-check",
            )
            verify_suite(path)
        if hashlib.sha256(exe.read_bytes()).digest() != self.image_hash:
            raise ValueError("Game changed while running acceptance")
