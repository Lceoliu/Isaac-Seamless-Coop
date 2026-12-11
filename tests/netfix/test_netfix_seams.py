"""netfix seam checker: passing and failing forks built in throwaway git repositories."""

from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
import subprocess

import pytest

ROOT = Path(__file__).resolve().parents[2]
SPEC = spec_from_file_location("check_seams", ROOT / "netfix/tools/check_seams.py")
check_seams = module_from_spec(SPEC)
SPEC.loader.exec_module(check_seams)

UPSTREAM = {
    "src/net/io.cpp": "int a() {\n    return 1;\n}\nint b() {\n    return 2;\n}\n",
    "src/bridge/main.lua": "local x = 1\nreturn x\n",
    "CMakeLists.txt": "project(x)\nadd_library(x x.cpp)\n",
    "docs/notes.md": "upstream notes\n",
}
MANIFEST = """upstream_ref = "upstream/main"
max_body = 3
[ownership]
paths = ["netfix/", "src/netfix/", "tests/netfix/"]
"""


def seam(seam_id, path, **extra):
    fields = "".join(f'{key} = "{value}"\n' for key, value in extra.items())
    return (
        f'[[seam]]\nid = "{seam_id}"\nfile = "{path}"\npurpose = "test"\n'
        f'capability = "test"\n{fields}'
    )


def git(repo, *args):
    subprocess.run(["git", *args], cwd=repo, check=True, capture_output=True)


@pytest.fixture
def fork(tmp_path):
    repo = tmp_path / "fork"
    repo.mkdir()
    git(repo, "init", "-q")
    for key, value in (
        ("user.name", "netfix test"),
        ("user.email", "netfix@example.invalid"),
        ("core.autocrlf", "false"),
        ("commit.gpgsign", "false"),
    ):
        git(repo, "config", key, value)
    write(repo, UPSTREAM)
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "-m", "upstream")
    git(repo, "branch", "upstream/main")
    return repo


def write(repo, files):
    for path, text in files.items():
        target = repo / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text, encoding="utf-8", newline="\n")


def run(repo, *extra):
    manifest = repo / "netfix/seams.toml"
    if not manifest.exists():
        write(repo, {"netfix/seams.toml": MANIFEST})
    return check_seams.main(["--repo", str(repo), *extra])


IO_WITH_SEAM = (
    "int a() {\n"
    "    // netfix-seam:begin S01 hook\n"
    "    hook();\n"
    "    // netfix-seam:end S01\n"
    "    return 1;\n"
    "}\nint b() {\n    return 2;\n}\n"
)


def test_registered_seam_and_owned_files_pass(fork, capsys):
    write(
        fork,
        {
            "netfix/seams.toml": MANIFEST + seam("S01", "src/net/io.cpp"),
            "src/net/io.cpp": IO_WITH_SEAM,
            "src/netfix/hook.cpp": "void hook() {}\n",
            "tests/netfix/hook_test.cpp": "int main() {}\n",
        },
    )
    assert run(fork, "--list") == 0
    output = capsys.readouterr().out
    assert "S01  src/net/io.cpp:2-4  body 1" in output
    git(fork, "add", "-A")
    git(fork, "commit", "-q", "-m", "netfix")
    assert run(fork, "--committed") == 0


def test_unregistered_upstream_change_fails(fork, capsys):
    write(fork, {"docs/notes.md": "upstream notes\nlocal note\n"})
    assert run(fork) == 1
    output = capsys.readouterr().out
    assert "docs/notes.md:1: upstream file changed but not registered" in output
    assert "docs/notes.md:2: changed line outside a seam" in output


def test_change_outside_the_markers_fails(fork, capsys):
    changed = IO_WITH_SEAM.replace("return 2;", "return 3;")
    write(
        fork,
        {"netfix/seams.toml": MANIFEST + seam("S01", "src/net/io.cpp"), "src/net/io.cpp": changed},
    )
    assert run(fork) == 1
    assert "src/net/io.cpp:8: changed line outside a seam" in capsys.readouterr().out


def test_removed_lines_must_sit_inside_a_seam(fork, capsys):
    # Deletes "return 2;" with no line added in its place: a pure removal hunk.
    inside = (
        "int a() {\n    // netfix-seam:begin S01\n    return 1;\n}\nint b() {\n}\n"
        "// netfix-seam:end S01\n"
    )
    write(
        fork,
        {
            "netfix/seams.toml": MANIFEST + seam("S01", "src/net/io.cpp", reason="wide"),
            "src/net/io.cpp": inside,
        },
    )
    assert run(fork) == 0
    outside = IO_WITH_SEAM.replace("    return 2;\n", "")
    write(fork, {"src/net/io.cpp": outside})
    assert run(fork) == 1
    assert "removed lines after this line, outside a seam" in capsys.readouterr().out


def test_missing_and_unknown_seams_fail(fork, capsys):
    write(
        fork,
        {
            "netfix/seams.toml": MANIFEST
            + seam("S01", "src/net/io.cpp")
            + seam("S02", "CMakeLists.txt"),
            "src/net/io.cpp": IO_WITH_SEAM.replace("S01", "S09"),
        },
    )
    assert run(fork) == 1
    output = capsys.readouterr().out
    assert "src/net/io.cpp:2: seam S09 is not registered" in output
    assert "src/net/io.cpp:1: registered seam S01 not found" in output
    assert "CMakeLists.txt:1: registered seam S02 not found" in output


def test_unpaired_and_misnamed_markers_fail(fork, capsys):
    write(
        fork,
        {
            "netfix/seams.toml": MANIFEST + seam("S01", "src/net/io.cpp"),
            "src/net/io.cpp": IO_WITH_SEAM.replace("    // netfix-seam:end S01\n", ""),
        },
    )
    assert run(fork) == 1
    assert "src/net/io.cpp:2: seam S01 has no end marker" in capsys.readouterr().out
    write(fork, {"src/net/io.cpp": IO_WITH_SEAM.replace("end S01", "end S02")})
    assert run(fork) == 1
    assert "src/net/io.cpp:4: seam S01 ends with the id S02" in capsys.readouterr().out


def test_seam_registered_for_another_file_fails(fork, capsys):
    write(
        fork,
        {
            "netfix/seams.toml": MANIFEST + seam("S01", "CMakeLists.txt"),
            "src/net/io.cpp": IO_WITH_SEAM,
        },
    )
    assert run(fork) == 1
    assert "seam S01 is registered for CMakeLists.txt" in capsys.readouterr().out


def test_new_files_outside_owned_paths_and_deletions_fail(fork, capsys):
    write(fork, {"src/net/extra.cpp": "int x;\n"})
    (fork / "docs/notes.md").unlink()
    assert run(fork) == 1
    output = capsys.readouterr().out
    assert "src/net/extra.cpp:1: new file outside the netfix-owned paths" in output
    assert "docs/notes.md:1: upstream file deleted" in output


def test_long_seam_needs_a_reason(fork, capsys):
    long_body = IO_WITH_SEAM.replace("    hook();\n", "    hook();\n" * 4)
    write(
        fork,
        {
            "netfix/seams.toml": MANIFEST + seam("S01", "src/net/io.cpp"),
            "src/net/io.cpp": long_body,
        },
    )
    assert run(fork) == 1
    assert "seam S01 has 4 lines (limit 3) and no reason" in capsys.readouterr().out
    write(
        fork,
        {"netfix/seams.toml": MANIFEST + seam("S01", "src/net/io.cpp", reason="needs four")},
    )
    assert run(fork) == 0


def test_lua_and_cmake_comment_markers(fork):
    write(
        fork,
        {
            "netfix/seams.toml": MANIFEST
            + seam("L1", "src/bridge/main.lua")
            + seam("C1", "CMakeLists.txt"),
            "src/bridge/main.lua": (
                "local x = 1\n-- netfix-seam:begin L1\nx = x + 1\n-- netfix-seam:end L1\nreturn x\n"
            ),
            "CMakeLists.txt": (
                "project(x)\n# netfix-seam:begin C1\ninclude(netfix/build.cmake)\n"
                "# netfix-seam:end C1\nadd_library(x x.cpp)\n"
            ),
        },
    )
    assert run(fork) == 0


def test_base_follows_the_merge_base_with_upstream(fork, capsys):
    write(
        fork,
        {
            "netfix/seams.toml": MANIFEST + seam("S01", "src/net/io.cpp"),
            "src/net/io.cpp": IO_WITH_SEAM,
        },
    )
    git(fork, "add", "-A")
    git(fork, "commit", "-q", "-m", "netfix")
    base = subprocess.run(
        ["git", "rev-parse", "upstream/main"], cwd=fork, capture_output=True, text=True, check=True
    ).stdout.strip()
    # A newer upstream commit merged into the fork moves the base with it.
    git(fork, "checkout", "-q", "upstream/main")
    write(fork, {"docs/notes.md": "upstream notes\nupstream 2\n"})
    git(fork, "commit", "-q", "-am", "upstream 2")
    git(fork, "checkout", "-q", "-")
    git(fork, "merge", "-q", "--no-edit", "upstream/main")
    assert run(fork, "--committed") == 0
    assert base[:12] not in capsys.readouterr().out
    # Against the old base the merged upstream change would look like ours.
    assert run(fork, "--committed", "--base", base) == 1


def test_cannot_run_without_the_upstream_reference(fork, capsys):
    git(fork, "branch", "-D", "upstream/main")
    assert run(fork) == 2
    assert "cannot run" in capsys.readouterr().err
