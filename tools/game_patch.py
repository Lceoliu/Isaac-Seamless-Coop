"""Create conservative, source-only Repentance+ candidates. Never modify a game file."""

import json
from pathlib import Path
import re

from audit_game_update import plus_catalog
from game_profiles import backend_metadata, entrypoint_rvas, source_profile

EDITION = "repentance_plus"
BACKEND = Path("src/engine/versions") / EDITION


class ReviewRequired(ValueError):
    """The current source contracts do not justify automatic migration."""


def reviewed_moves(sites):
    unsafe = [
        k
        for k, row in sites.items()
        if row["status"] not in ("unchanged", "moved") or len(row["candidates"]) != 1
    ]
    if not sites or unsafe:
        raise ReviewRequired(f"{len(unsafe)} sites need review: {', '.join(unsafe)}")
    return {k: row["candidates"][0] for k, row in sites.items()}


def next_profile(profile, before, after):
    markers = after["version_markers"]
    if len(markers) != 1 or len(before["version_markers"]) != 1:
        raise ReviewRequired("Expected exactly one game build marker")
    old, new = before["version_markers"][0], markers[0]
    if old != {"game_build": profile["game_build"], "rva": profile["version_rva"]}:
        raise ReviewRequired("Snapshot does not belong to this backend")
    pattern = r"1\.9\.[0-9]+\.[0-9]+\.J[0-9]+"
    if not re.fullmatch(pattern, new["game_build"]):
        raise ReviewRequired("Unexpected game version family")
    previous = tuple(map(int, re.findall(r"\d+", old["game_build"])))
    current = tuple(map(int, re.findall(r"\d+", new["game_build"])))
    if previous[:3] != current[:3] or current <= previous:
        raise ReviewRequired("Only forward patches within the same game series are automatic")
    if before["image_base"] != after["image_base"] or sorted(before["imports"]) != sorted(
        after["imports"]
    ):
        raise ReviewRequired("Image base or native libraries changed")
    sections = []
    for expected in profile["sections"]:
        original = [s for s in before["sections"] if s["rva"] == expected["start"]]
        if len(original) != 1 or original[0]["size"] != expected["size"]:
            raise ReviewRequired("Unexpected baseline section")
        matches = [s for s in after["sections"] if s["name"] == original[0]["name"]]
        if len(matches) != 1 or matches[0]["flags"] != original[0]["flags"]:
            raise ReviewRequired("Layout or section permissions changed")
        sections.append(dict(expected, start=matches[0]["rva"], size=matches[0]["size"]))
    return dict(
        profile,
        game_build=new["game_build"],
        version_rva=new["rva"],
        sections=sections,
        minimum_image_size=max(s["start"] + s["size"] for s in sections),
    )


def rewrite_sites(source, sites):
    """Replace only named constants. Changes to layouts or patch instructions need review."""
    target = reviewed_moves(sites)
    entries = entrypoint_rvas(EDITION, root=source)
    changed = {k for k, row in sites.items() if row["before"] != target[k]}
    extra = changed.difference(entries)
    if extra:
        raise ReviewRequired("Non-entrypoint changes: " + ", ".join(sorted(extra)))
    if not entries or not entries.keys() <= target.keys():
        raise ReviewRequired("Incomplete entrypoint catalog")
    if any(sites[k]["before"] != old for k, old in entries.items()):
        raise ReviewRequired("Stale entrypoint snapshot")
    if len(set(target.values())) < len({s["before"] for s in sites.values()}):
        raise ReviewRequired("Previously distinct sites would collide")
    directory = source / BACKEND
    path = directory / "entrypoints.h"
    text = path.read_text(encoding="utf8")
    pattern = r"(std::uint32_t (\w+) = )0x[0-9a-f]+;"
    text = re.sub(
        pattern, lambda m: m[1] + hex(target[m[2]]) + ";" if m[2] in changed else m[0], text
    )
    path.write_bytes(text.encode())
    lab = directory / "lab_observations.psd1"
    text = lab.read_text(encoding="utf8")
    for key, name in (("manager", "manager"), ("menus", "menuManager"), ("game", "game")):
        if name in changed:
            text, count = re.subn(
                rf"(?m)^(\s*{key} = ){hex(entries[name])}$",
                lambda m: m[1] + hex(target[name]),
                text,
            )
            if count != 1:
                raise ReviewRequired("Stale lab observer: " + key)
    lab.write_bytes(text.encode())
    return target


def generate(source, report, raw, normalized, check_game):
    """Keep all original signatures and masks; check the result against the actual new image."""
    profile = next_profile(backend_metadata(root=source), report["baseline"], report["current"])
    target = rewrite_sites(source, report["sites"])
    path = source / BACKEND / "profile.json"
    path.write_bytes((json.dumps(profile, indent=4, ensure_ascii=False) + "\n").encode())
    try:
        candidate = source_profile(root=source)
        check_game(raw, candidate)
        addresses, _ = plus_catalog(candidate, normalized, root=source)
    except ValueError as error:
        raise ReviewRequired(str(error)) from error
    if addresses != target:
        raise ReviewRequired("Candidate and audit catalog do not agree")
    version = source / "VERSION"
    major, minor, patch = version.read_text().strip().split(".")
    tag = f"{major}.{minor}.{int(patch) + 1}"
    version.write_bytes((tag + "\n").encode())
    revision = source / "netfix/VERSION"
    revision.write_bytes(f"{int(revision.read_text()) + 1}\n".encode())
    return tag
