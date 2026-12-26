"""Offline gates for the opt-in game maintenance worker."""

import json
from types import SimpleNamespace
import pytest

import maintain_game as maintenance
from game_patch import BACKEND, ReviewRequired, next_profile, reviewed_moves, rewrite_sites
from testing.game_update import verify_suite


def test_download_and_staging_are_not_updates():
    base = '"appid" "250900"\n"buildid" "120"\n"StateFlags" "4"\n'
    assert maintenance.steam_build(base) == "120"
    for tail in (
        '"TargetBuildID" "121"',
        '"BytesToDownload" "5" "BytesDownloaded" "4"',
        '"BytesToStage" "7" "BytesStaged" "0"',
    ):
        assert maintenance.steam_build(base + tail) is None
    assert maintenance.steam_build(base.replace('"4"', '"1026"')) is None
    assert maintenance.steam_build(base.replace("250900", "999")) is None


@pytest.mark.parametrize("problem", ["guard_changed", "ambiguous", "unresolved"])
def test_review_stops_before_copy_and_build(tmp_path, problem):
    rows = {"site": {"status": problem, "before": 30, "candidates": [40]}}
    with pytest.raises(ReviewRequired):
        maintenance.stage(None, tmp_path, None, {"sites": rows}, None, None)
    assert not list(tmp_path.iterdir())


def test_candidate_changes_only_checked_constants_and_aliases(tmp_path):
    folder = tmp_path / BACKEND
    folder.mkdir(parents=True)
    header = folder / "entrypoints.h"
    header.write_text("std::uint32_t manager = 0x110;\nstd::uint32_t other = 0x150;\n")
    observer = folder / "lab_observations.psd1"
    observer.write_text("    manager = 0x110\n    field = 0x110\n")
    rows = {
        "manager": {"before": 0x110, "status": "moved", "candidates": [0x120]},
        "other": {"before": 0x150, "status": "unchanged", "candidates": [0x150]},
    }
    rewrite_sites(tmp_path, rows)
    assert "manager = 0x120;" in header.read_text()
    assert observer.read_text() == "    manager = 0x120\n    field = 0x110\n"
    with pytest.raises(ReviewRequired, match="Stale"):
        rewrite_sites(tmp_path, rows)
    rows["other"]["candidates"] = []
    with pytest.raises(ReviewRequired):
        reviewed_moves(rows)


def test_version_gate_holds_for_layout_or_family_change():
    old = {"game_build": "1.9.7.22.J527", "rva": 30}
    profile = {
        "game_build": old["game_build"],
        "version_rva": 30,
        "sections": [{"start": 16, "size": 64, "flags": 4}],
    }
    before = {
        "version_markers": [old],
        "sections": [{"name": ".text", "rva": 16, "size": 64, "flags": 5}],
        "image_base": 100,
        "imports": ["normal"],
    }
    new = {"game_build": "1.9.7.23.J528", "rva": 35}
    after = dict(before, version_markers=[new])
    assert next_profile(profile, before, after)["version_rva"] == 35
    for bad in [
        dict(after, imports=["unknown"]),
        dict(after, sections=[]),
        dict(after, version_markers=[old, new]),
        dict(after, version_markers=[dict(new, game_build="1.9.7.19.J510")]),
        dict(after, version_markers=[dict(new, game_build="1.9.9.1.J800")]),
    ]:
        with pytest.raises(ReviewRequired):
            next_profile(profile, before, bad)


def test_watch_debounces_and_ignores_active_games(tmp_path, monkeypatch):
    args = SimpleNamespace(game=tmp_path, state=tmp_path, action="watch", tier="patch")
    monkeypatch.setattr(maintenance, "ready", lambda _: ["5", 100, 10])
    monkeypatch.setattr(maintenance, "running", lambda: True)
    assert maintenance.tick(args) == "waiting"
    assert not list(tmp_path.iterdir())
    monkeypatch.setattr(maintenance, "running", lambda: False)
    monkeypatch.setattr(maintenance, "process", lambda *args: "unchanged")
    assert maintenance.tick(args) == "unchanged"
    assert maintenance.tick(args) == "already-seen"


def test_never_accept_without_restoration_or_with_heap_dump(tmp_path):
    engine = tmp_path / "engine"
    engine.mkdir()
    result = {
        "scenario_pass": True,
        "clean_exit": True,
        "heap_watch": {p: {"exit_code": 0, "dump_count": 0} for p in ("host", "client")},
        "process_exit": {p: {"exit_code": 0} for p in ("host", "client")},
    }
    (engine / "result.json").write_text(json.dumps(result))
    report = tmp_path / "report.json"
    report.write_text(json.dumps({"passed": True, "restored": False}))
    with pytest.raises(ValueError):
        verify_suite(tmp_path)
    report.write_text(json.dumps({"passed": True, "restored": True}))
    verify_suite(tmp_path)
    result["heap_watch"]["client"]["dump_count"] = 1
    (engine / "result.json").write_text(json.dumps(result))
    with pytest.raises(ValueError):
        verify_suite(tmp_path)
