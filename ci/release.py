#!/usr/bin/env python3
"""Cut a release from a Mac, only once the performance gate and the free checks pass for this source.

    python3 ci/release.py            # check, build the AreaList Pro adapter, tag vVERSION locally
    python3 ci/release.py --push     # ...attach the adapter to a draft and push the tag, which
                                     # starts the signed release workflow (GH_TOKEN with repo access)
    python3 ci/release.py --rc 1     # vVERSION-rc.1 instead
    python3 ci/release.py --dry-run  # check only

The performance gate needs a licensed graphical 4D, so it does not run here: it reads the
receipt `measure_cost.py --check --receipt` wrote on a Mac and refuses a release whose source
changed since. The AreaList Pro adapter needs the licensed AreaList Pro plugin, which no CI
runner has: this builds it here (the plugin is found as build_component.py finds it) and the
signed workflow packages it, so every release carries it. Run it on your own Mac; nothing here needs a GitHub runner of its own.
"""
import argparse
import json
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "ci"))
import area_list_input  # noqa: E402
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
    head = git("rev-parse", "HEAD").stdout.strip()
    existing = git("rev-parse", "-q", "--verify", f"refs/tags/{tag}^{{commit}}")
    # A tag this script made on HEAD, not yet pushed, can be resumed with --push.
    remote = git("ls-remote", "--tags", "origin", f"refs/tags/{tag}").stdout.strip()
    resume = existing.returncode == 0 and existing.stdout.strip() == head and not remote
    if existing.returncode == 0 and not resume:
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
    # The AreaList Pro adapter, built from this exact source.
    for command in (["python3", "build.py"], ["python3", "ci/download_tool4d.py"],
                    ["python3", "build_component.py", "--tool4d", "build/toolchain/tool4d.app", "--area-list"],
                    ["python3", "ci/area_list_input.py", "pack", "dist/" + area_list_input.ASSET]):
        if subprocess.run(command, cwd=ROOT).returncode:
            print("FAIL: " + " ".join(command) + (" (AreaList Pro must be installed: see build_component.py --alp-plugin)" if "--area-list" in command else ""))
            return 1
    if not resume:
        if git("tag", "-a", tag, "-m", f"Release {tag}").returncode:
            print(f"FAIL: could not create {tag}")
            return 1
        print(f"Tagged {tag}")
    if not args.push:
        print(f"Run again with --push, or attach dist/{area_list_input.ASSET} to a draft release for {tag} and push the tag")
        return 0
    # Attach the adapter to a draft for the tag first: the workflow the tag starts fetches it.
    draft = area_list_input.draft_for(tag) or area_list_input.api(
        f"/repos/{area_list_input.REPOSITORY}/releases", method="POST",
        data=json.dumps({"tag_name": area_list_input.input_tag(tag), "target_commitish": head, "name": area_list_input.input_name(tag), "draft": True,
                         "body": "Input for the signed release workflow; replaced by the signed draft."}).encode())
    for asset in draft.get("assets", []):
        if asset["name"] == area_list_input.ASSET:
            area_list_input.api(f"/repos/{area_list_input.REPOSITORY}/releases/assets/{asset['id']}", method="DELETE")
    area_list_input.api(f"https://uploads.github.com/repos/{area_list_input.REPOSITORY}/releases/{draft['id']}/assets?name={area_list_input.ASSET}",
                        method="POST", data=(ROOT / "dist" / area_list_input.ASSET).read_bytes(), base="https://uploads.github.com")
    print(f"Attached {area_list_input.ASSET} to the draft for {tag}")
    return subprocess.run(["git", "push", "origin", tag], cwd=ROOT).returncode


if __name__ == "__main__":
    sys.exit(main())
