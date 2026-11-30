#!/usr/bin/env python3
"""Tag a release, only once the performance gate and the free checks pass for this exact source.

    python3 ci/release.py            # check, then create the annotated tag vVERSION
    python3 ci/release.py --push     # ...and push it, which starts the signed release workflow
    python3 ci/release.py --rc 1     # vVERSION-rc.1 instead
    python3 ci/release.py --dry-run  # check only

The performance gate needs a licensed graphical 4D, so it does not run here: it reads the
receipt `measure_cost.py --check --receipt` wrote on a Mac and refuses a release whose source
changed since. Run the benchmark on your own Mac or a Stagehand macOS workspace, commit the
receipt, then run this. Nothing here uses a GitHub runner.
"""
import argparse
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "ci"))
import perf_gate  # noqa: E402

FREE_CHECKS = (
    ["python3", "ci/check_repository.py"],
    ["python3", "tests/test_grid_scaling.py"],
    ["python3", "tests/test_perf_gate.py"],
)


def git(*args):
    return subprocess.run(["git", *args], cwd=ROOT, capture_output=True, text=True)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--rc", type=int, help="Tag a release candidate, vVERSION-rc.N")
    parser.add_argument("--push", action="store_true", help="Push the tag to origin")
    parser.add_argument("--dry-run", action="store_true", help="Run the checks without tagging")
    args = parser.parse_args(argv)
    version = (ROOT / "VERSION").read_text().strip()
    tag = f"v{version}" + (f"-rc.{args.rc}" if args.rc else "")
    failures = []
    if git("status", "--porcelain").stdout.strip():
        failures.append("The working tree has uncommitted changes: the receipt and the tag must name committed source")
    if git("rev-parse", "-q", "--verify", f"refs/tags/{tag}").returncode == 0:
        failures.append(f"Tag {tag} already exists: releases are never replaced")
    for command in FREE_CHECKS:
        if subprocess.run(command, cwd=ROOT).returncode:
            failures.append("Failed: " + " ".join(command))
    gate = perf_gate.problems()
    failures += ["Performance gate: " + problem for problem in gate]
    if not gate:
        print("PASS: performance receipt matches this source")
    if failures:
        for failure in failures:
            print("FAIL:", failure)
        print("\nRun on a Mac with 4D 20.8 and Accessibility permission, then commit the receipt:\n"
              "  python3 build.py && python3 build_component.py --tool4d build/toolchain/tool4d.app\n"
              "  python3 measure_cost.py --server '/Applications/4D/4D Server.app' --check --receipt")
        return 1
    if args.dry_run:
        print(f"PASS: {tag} is ready to tag")
        return 0
    if git("tag", "-a", tag, "-m", f"Release {tag}").returncode:
        print(f"FAIL: could not create {tag}")
        return 1
    print(f"Tagged {tag}")
    if args.push:
        return subprocess.run(["git", "push", "origin", tag], cwd=ROOT).returncode
    print(f"Push it with: git push origin {tag}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
