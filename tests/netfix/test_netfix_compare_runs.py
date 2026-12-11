"""netfix case-by-case regression comparison of two JUnit reports."""

from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SPEC = spec_from_file_location("compare_runs", ROOT / "netfix/tools/compare_runs.py")
compare_runs = module_from_spec(SPEC)
SPEC.loader.exec_module(compare_runs)


def report(path, cases):
    body = "".join(
        f'<testcase classname="{name}" name="{name}">{"<failure/>" if failed else ""}</testcase>'
        for name, failed in cases.items()
    )
    path.write_text(f"<testsuite>{body}</testsuite>", encoding="utf-8")
    return str(path)


def test_identical_outcomes_with_our_new_cases_pass(tmp_path):
    baseline = report(tmp_path / "a.xml", {"net.codec": False, "net.lobby": True})
    current = report(
        tmp_path / "b.xml",
        {"net.codec": False, "net.lobby": True, "netfix.wire": False, "netfix.udp-lan": True},
    )
    assert compare_runs.main([baseline, current, "--ours", "netfix."]) == 1
    expected = ["--ours", "netfix.", "--expect-fail", "netfix.udp-lan::netfix.udp-lan"]
    assert compare_runs.main([baseline, current, *expected]) == 0


def test_changed_missing_or_foreign_cases_fail(tmp_path):
    baseline = report(tmp_path / "a.xml", {"net.codec": False, "net.lobby": True})
    for cases in (
        {"net.codec": True, "net.lobby": True},
        {"net.codec": False, "net.lobby": False},
        {"net.codec": False},
        {"net.codec": False, "net.lobby": True, "core.extra": False},
    ):
        current = report(tmp_path / "b.xml", cases)
        assert compare_runs.main([baseline, current, "--ours", "netfix."]) == 1
