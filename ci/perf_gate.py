#!/usr/bin/env python3
"""The performance gate's receipt: proof that the current source passed `measure_cost.py --check`.

The benchmark needs a licensed graphical 4D on a Mac, which CI does not have. So a maintainer
runs it on their own Mac, and it writes a receipt into the repository: the hash of every source
file that can change what the bridge costs, the budget it was checked against, and the results.
Cutting a release verifies the receipt against the source being released, in seconds, without 4D.

    python3 ci/perf_gate.py status    # say whether the receipt matches; never fails
    python3 ci/perf_gate.py verify    # fail unless a passing receipt matches this source
    python3 ci/perf_gate.py hash      # print the source hash a receipt must carry
"""
import argparse
import hashlib
import json
from pathlib import Path
import statistics
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
BUDGET = ROOT / "performance-budget.json"
RECEIPT = ROOT / "validation/performance-receipt.json"
# What can change the bridge's cost, or how it is measured and judged. Documentation, release
# notes, VERSION, tests and other validation records cannot, so editing them keeps a receipt.
SOURCES = ("src/", "host/", "vendor/", "build.py", "build_component.py", "install_host_methods.py",
           "manifest.json", "VERSION", "measure_cost.py", "server_list_fixture.py", "package_release.py", "performance-budget.json",
           "tests/mac_ax.py", "tests/fixture_desktop.py", "tests/ReadScreen.swift")


def source_files(root=ROOT):
    names = subprocess.check_output(["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", *SOURCES],
                                    cwd=root, text=True).split("\0")
    return sorted(name for name in names if name and (root / name).is_file())


def source_hash(root=ROOT):
    digest = hashlib.sha256()
    for name in source_files(root):
        digest.update(name.encode() + b"\0")
        # Line endings do not change what runs; a checkout's autocrlf must not void the receipt.
        digest.update(hashlib.sha256((root / name).read_bytes().replace(b"\r\n", b"\n")).digest())
    return digest.hexdigest()


def budget_hash(path=BUDGET):
    return hashlib.sha256(Path(path).read_bytes().replace(b"\r\n", b"\n")).hexdigest()


def metric(report, path):
    """A number in a measure_cost.py report, by dotted path such as phases.scroll.over100Ms."""
    value = report
    for part in path.split("."):
        if not isinstance(value, dict) or part not in value:
            return None
        value = value[part]
    return value if isinstance(value, (int, float)) and not isinstance(value, bool) else None


def judge(mode, reports):
    """The median of each budgeted metric across runs, against its limit. A metric missing from
    any run fails: a benchmark that stopped measuring something must not pass for it."""
    rows, passed = [], True
    for path, limit in mode["limits"].items():
        values = [metric(r, path) for r in reports]
        known = [v for v in values if v is not None]
        value = statistics.median(known) if known and len(known) == len(values) else None
        ok = value is not None and ("max" not in limit or value <= limit["max"]) and ("min" not in limit or value >= limit["min"])
        passed &= ok
        rows.append({"metric": path, "median": value, "runs": values, **limit, "passed": ok})
    return passed, rows


def problems(receipt_path=RECEIPT, root=ROOT, budget_path=BUDGET):
    """Why the receipt does not prove this source passed, or an empty list when it does."""
    path = Path(receipt_path)
    if not path.exists():
        return [f"No performance receipt at {path.relative_to(root) if path.is_relative_to(root) else path}"]
    try:
        receipt = json.loads(path.read_text())
    except ValueError as error:
        return [f"Unreadable performance receipt: {error}"]
    found = []
    if receipt.get("passed") is not True:
        found.append("The receipt records a failed check")
    if receipt.get("sourceSha256") != source_hash(root):
        found.append("The source changed since the receipt was written: run measure_cost.py --check --receipt again")
    if receipt.get("budgetSha256") != budget_hash(budget_path):
        found.append("The budget changed since the receipt was written")
    budget = json.loads(Path(budget_path).read_text())
    missing = sorted(set(budget["modes"]) - set(receipt.get("modes", {})))
    if missing:
        found.append("The receipt omits modes: " + ", ".join(missing))
    for name, mode in receipt.get("modes", {}).items():
        expected = budget["modes"].get(name)
        runs = mode.get("runs", [])
        if expected is None:
            continue
        if (mode.get("variant"), mode.get("wake")) != (expected["variant"], expected["wake"]):
            found.append(f"Mode {name} measured another install than the budget names")
        if len(runs) < budget.get("minimumRuns", 1):
            found.append(f"Mode {name} has {len(runs)} runs; the budget needs {budget.get('minimumRuns', 1)}")
        # Judge the recorded runs again: a receipt's own verdict is not trusted.
        passed, rows = judge(expected, runs)
        if not passed or mode.get("passed") is not True:
            found.append(f"Mode {name} is over its budget: " + ", ".join(r["metric"] for r in rows if not r["passed"]))
    return found


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("command", choices=("status", "verify", "hash"))
    parser.add_argument("--receipt", type=Path, default=RECEIPT)
    args = parser.parse_args(argv)
    if args.command == "hash":
        print(source_hash())
        return 0
    found = problems(args.receipt)
    if not found:
        receipt = json.loads(args.receipt.read_text())
        print(f"PASS: performance receipt matches this source ({receipt.get('checkedAt')}, {receipt.get('application')})")
        return 0
    for problem in found:
        print(("FAIL: " if args.command == "verify" else "NOTE: ") + problem)
    return 1 if args.command == "verify" else 0


if __name__ == "__main__":
    sys.exit(main())
