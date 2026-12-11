#!/usr/bin/env python3
"""Check that the netfix fork changes upstream files only inside registered seams.

Compares the working tree (or HEAD with --committed) with the merge base of HEAD
and the upstream branch named in netfix/seams.toml, and fails when:
  * an added file lies outside the netfix-owned paths;
  * an upstream file was deleted or renamed;
  * a modified upstream file is not registered in the manifest;
  * a changed or removed upstream line lies outside a registered marker pair;
  * a registered seam is missing, unpaired, duplicated or registered for another file;
  * a seam body is longer than max_body lines and the manifest gives no reason.
Problems are printed as <path>:<line>: <message>. Exit status: 0 clean, 1 problems,
2 the check could not run.
"""

import argparse
from dataclasses import dataclass
from pathlib import Path
import re
import subprocess
import sys

try:
    import tomllib
except ModuleNotFoundError:  # Python 3.10
    tomllib = None

MARKER = re.compile(r"^\s*(?://|--|#|;)\s*netfix-seam:(begin|end)\b\s*(\S*)")
HUNK = re.compile(r"^@@ -\d+(?:,\d+)? \+(\d+)(?:,(\d+))? @@")


class Unavailable(Exception):
    """The check cannot run (no git, no manifest, unknown base)."""


@dataclass
class Region:
    seam: str
    begin: int  # 1-based line of the begin marker
    end: int  # 1-based line of the end marker

    @property
    def body(self):
        return self.end - self.begin - 1


def git(repo, *args, binary=False):
    result = subprocess.run(["git", *args], cwd=repo, capture_output=True, check=False)
    if result.returncode:
        raise Unavailable(
            f"git {' '.join(args)}: {result.stderr.decode('utf-8', 'replace').strip()}"
        )
    return result.stdout if binary else result.stdout.decode("utf-8", "replace")


def load_manifest(path):
    if tomllib is None:
        raise Unavailable("Python 3.11 or newer is required (tomllib)")
    try:
        manifest = tomllib.loads(path.read_text(encoding="utf-8"))
    except (OSError, tomllib.TOMLDecodeError) as error:
        raise Unavailable(f"{path}: {error}") from error
    owned = manifest.get("ownership", {}).get("paths", [])
    seams = manifest.get("seam", [])
    if not owned or not all(isinstance(prefix, str) and prefix for prefix in owned):
        raise Unavailable(f"{path}: [ownership] paths must list netfix path prefixes")
    for seam in seams:
        if not {"id", "file", "purpose", "capability"} <= set(seam):
            raise Unavailable(f"{path}: every [[seam]] needs id, file, purpose and capability")
    return manifest


def owned(path, prefixes):
    return any(path.startswith(prefix) for prefix in prefixes)


def parse_regions(path, lines, problems):
    regions, current = [], None
    for number, line in enumerate(lines, start=1):
        match = MARKER.match(line)
        if not match:
            continue
        kind, seam = match.groups()
        if not seam:
            problems.append(f"{path}:{number}: seam marker without an id")
        elif kind == "begin":
            if current:
                problems.append(f"{path}:{number}: seam {seam} begins inside seam {current[0]}")
            current = (seam, number)
        elif not current:
            problems.append(f"{path}:{number}: seam {seam} ends without a begin marker")
        elif current[0] != seam:
            problems.append(f"{path}:{number}: seam {current[0]} ends with the id {seam}")
            current = None
        else:
            regions.append(Region(seam, current[1], number))
            current = None
    if current:
        problems.append(f"{path}:{current[1]}: seam {current[0]} has no end marker")
    return regions


def changed_lines(repo, base, path, committed):
    """New-file lines added by the diff, and positions after which lines were removed."""
    args = ["diff", "-U0", "--no-color", "--no-ext-diff", base]
    if committed:
        args.append("HEAD")
    added, removed = [], []
    for line in git(repo, *args, "--", path).splitlines():
        match = HUNK.match(line)
        if not match:
            continue
        start, count = int(match[1]), int(match[2] or 1)
        if count:
            added.extend(range(start, start + count))
        else:
            removed.append(start)
    return added, removed


def changes(repo, base, committed):
    args = ["diff", "--name-status", "--no-renames", "-z", base]
    if committed:
        args.append("HEAD")
    fields = git(repo, *args).split("\0")
    result = [(fields[i][0], fields[i + 1]) for i in range(0, len(fields) - 1, 2)]
    if not committed:
        untracked = git(repo, "ls-files", "--others", "--exclude-standard", "-z").split("\0")
        result.extend(("A", path) for path in untracked if path)
    return result


def content(repo, path, committed):
    if committed:
        return git(repo, "show", f"HEAD:{path}")
    return (repo / path).read_text(encoding="utf-8", errors="replace")


def resolve_base(repo, manifest, base):
    if base:
        return git(repo, "rev-parse", "--verify", base + "^{commit}").strip()
    ref = manifest.get("upstream_ref", "upstream/main")
    return git(repo, "merge-base", "HEAD", ref).strip()


def check(repo, manifest, base, committed):
    """Returns (problems, seam table rows)."""
    prefixes = manifest["ownership"]["paths"]
    limit = manifest.get("max_body", 3)
    seams = {}
    problems = []
    for seam in manifest.get("seam", []):
        if seam["id"] in seams:
            problems.append(f"netfix/seams.toml: seam {seam['id']} is registered twice")
        if owned(seam["file"], prefixes):
            problems.append(f"netfix/seams.toml: seam {seam['id']} names a netfix-owned file")
        seams[seam["id"]] = seam
    registered = {seam["file"] for seam in seams.values()}
    found = {}
    rows = []
    for status, path in changes(repo, base, committed):
        if owned(path, prefixes):
            continue
        if status == "A":
            problems.append(f"{path}:1: new file outside the netfix-owned paths")
            continue
        if status == "D":
            problems.append(f"{path}:1: upstream file deleted")
            continue
        if path not in registered:
            problems.append(f"{path}:1: upstream file changed but not registered in seams.toml")
        lines = content(repo, path, committed).splitlines()
        regions = parse_regions(path, lines, problems)
        for region in regions:
            seam = seams.get(region.seam)
            if not seam:
                problems.append(f"{path}:{region.begin}: seam {region.seam} is not registered")
            elif seam["file"] != path:
                problems.append(
                    f"{path}:{region.begin}: seam {region.seam} is registered for {seam['file']}"
                )
            elif region.seam in found:
                problems.append(f"{path}:{region.begin}: seam {region.seam} appears twice")
            else:
                found[region.seam] = region
                if region.body > limit and not seam.get("reason"):
                    problems.append(
                        f"{path}:{region.begin}: seam {region.seam} has {region.body} lines "
                        f"(limit {limit}) and no reason in seams.toml"
                    )
                rows.append((region.seam, path, region.begin, region.end, region.body))
        added, removed = changed_lines(repo, base, path, committed)
        for number in added:
            if not any(r.begin <= number <= r.end for r in regions):
                problems.append(f"{path}:{number}: changed line outside a seam")
        for number in removed:
            if not any(r.begin <= number < r.end for r in regions):
                problems.append(f"{path}:{number}: removed lines after this line, outside a seam")
    for seam_id, seam in seams.items():
        if seam_id not in found:
            problems.append(f"{seam['file']}:1: registered seam {seam_id} not found")
    return problems, sorted(rows)


def main(argv=None):
    root = Path(__file__).resolve().parents[2]
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--repo", type=Path, default=root, help="fork checkout (default: here)")
    parser.add_argument("--manifest", type=Path, help="default: <repo>/netfix/seams.toml")
    parser.add_argument("--base", help="base commit (default: merge base with upstream_ref)")
    parser.add_argument("--committed", action="store_true", help="check HEAD, not the worktree")
    parser.add_argument("--list", action="store_true", help="print every seam region")
    args = parser.parse_args(argv)
    repo = args.repo.resolve()
    try:
        manifest = load_manifest(args.manifest or repo / "netfix/seams.toml")
        base = resolve_base(repo, manifest, args.base)
        problems, rows = check(repo, manifest, base, args.committed)
    except Unavailable as error:
        print(f"check_seams: cannot run: {error}", file=sys.stderr)
        return 2
    if args.list:
        for seam, path, begin, end, body in rows:
            print(f"{seam}  {path}:{begin}-{end}  body {body}")
    for problem in problems:
        print(problem)
    if problems:
        print(f"check_seams: {len(problems)} problem(s) against {base[:12]}")
        return 1
    print(f"check_seams: OK, {len(rows)} seam(s) against {base[:12]}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
