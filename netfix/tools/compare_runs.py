#!/usr/bin/env python3
"""Compare two JUnit reports case by case (CTest --output-junit or pytest --junitxml).

    compare_runs.py BASELINE.xml CURRENT.xml [--ours PREFIX ...]

Every case of the baseline must exist in the current report with the same outcome
(passed, failed, error or skipped). Cases only in the current report are listed
separately; those whose name starts with one of the --ours prefixes must pass,
unless they are listed with --expect-fail. Exit status 0 when the reports agree.
"""

import argparse
from pathlib import Path
import sys
import xml.etree.ElementTree as ET


def outcomes(path):
    root = ET.parse(path).getroot()
    result = {}
    for case in root.iter("testcase"):
        name = case.get("name", "")
        if case.get("classname"):
            name = f"{case.get('classname')}::{name}"
        if case.find("failure") is not None:
            state = "failed"
        elif case.find("error") is not None:
            state = "error"
        elif case.find("skipped") is not None:
            state = "skipped"
        else:
            state = "passed"
        # pytest reports a collection error and a failing case under the same name.
        if name in result and result[name] != "passed":
            continue
        result[name] = state
    return result


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("baseline", type=Path)
    parser.add_argument("current", type=Path)
    parser.add_argument("--ours", action="append", default=[], help="prefix of our cases")
    parser.add_argument(
        "--expect-fail", action="append", default=[], help="our case allowed to fail"
    )
    args = parser.parse_args(argv)
    before, after = outcomes(args.baseline), outcomes(args.current)
    problems = []
    for name, state in sorted(before.items()):
        if name not in after:
            problems.append(f"missing  {name} (baseline {state})")
        elif after[name] != state:
            problems.append(f"changed  {name}: {state} -> {after[name]}")
    added = sorted(set(after) - set(before))
    for name in added:
        ours = any(name.startswith(prefix) for prefix in args.ours)
        note = ""
        if not ours:
            problems.append(f"unknown  {name}: {after[name]} (not in the baseline, not ours)")
        elif after[name] != "passed" and name not in args.expect_fail:
            problems.append(f"ours     {name}: {after[name]}")
        elif name in args.expect_fail:
            note = " (expected here)"
        print(f"new      {name}: {after[name]}{note}")
    counts = {}
    for state in before.values():
        counts[state] = counts.get(state, 0) + 1
    print(
        f"baseline {len(before)} cases {dict(sorted(counts.items()))}; current {len(after)} cases"
    )
    for problem in problems:
        print(problem)
    print("compare_runs: " + ("identical baseline outcomes" if not problems else "DIFFERENT"))
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
