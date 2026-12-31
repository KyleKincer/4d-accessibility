#!/usr/bin/env python3
"""Run the light answers' failure cases, each in a process of its own. No 4D is needed."""
import argparse
from pathlib import Path
import subprocess
import sys

CASES = ["reopen", "early", "load", "load-cpp", "watch", "keys", "held", "settable"]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--case", action="append", choices=CASES)
parser.add_argument("--arch", action="append", choices=["arm64", "x86_64"], help="default: this Mac's own")
args = parser.parse_args()
root = Path(__file__).resolve().parent
(root / "build").mkdir(exist_ok=True)
failures = []
for arch in args.arch or [subprocess.run(["uname", "-m"], check=True, capture_output=True, text=True).stdout.strip()]:
    binary = root / f"build/LightAnswersTests-{arch}"
    subprocess.run([
        "xcrun", "clang++", "-arch", arch, "-std=c++17", "-fobjc-arc", "-O2", "-Wall", "-Wextra", "-Werror", "-I", str(root / "src"),
        str(root / "tests/LightAnswersTests.mm"), *(str(root / f"src/{name}.mm") for name in (
            "Session", "Grid", "Bridge", "GridNative", "NativeLayout", "DrawnText", "InternalForms", "InternalTable", "MessageDialogs", "ProgressWindows",
            "QueryEditor", "QuickReport", "OrderByEditor", "FormulaEditor", "GenericForms", "FormCatalog", "Activation", "LightAnswers", "FormRecords")),
        "-framework", "CoreText", "-framework", "QuartzCore", "-framework", "Cocoa", "-lz", "-o", str(binary)], check=True)
    for case in args.case or CASES:
        try:
            result = subprocess.run([str(binary), case], capture_output=True, text=True, timeout=60)
            code, lines = result.returncode, result.stdout.splitlines() + result.stderr.splitlines()
        except subprocess.TimeoutExpired:
            code, lines = "timeout", []
        detail = "; ".join(line for line in lines if not line.startswith("PASS"))[:400]
        print(f"{'ok  ' if code == 0 else 'FAIL'} {arch} {case}: exit {code} {detail}", flush=True)
        if code != 0:
            failures.append((arch, case))
sys.exit(1 if failures else 0)
