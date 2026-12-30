#!/usr/bin/env python3
"""Run the bridge against windows that are being deallocated. --run requires an unlocked desktop.

Each case runs in its own process, because the failure ends the process. --source builds another
checkout's src/ with these tests, and --expect-abort requires every case to abort
in the Objective-C runtime there, which shows that the cases reproduce the failure.
"""
import argparse
from pathlib import Path
import signal
import subprocess
import sys

CASES = ["paint", "observe", "refresh", "sentinel"]  # Each aborts without the fix; "light" fails a check.
parser = argparse.ArgumentParser()
parser.add_argument("--run", action="store_true")
parser.add_argument("--arch", action="append", choices=["arm64", "x86_64"], help="default: this Mac's own")
parser.add_argument("--source", type=Path, help="another checkout to build src/ from")
parser.add_argument("--expect-abort", action="store_true")
parser.add_argument("--churn", type=int, default=40, help="windows to open and close under load")
parser.add_argument("--repeat", type=int, default=1, help="churn runs")
args = parser.parse_args()
root = Path(__file__).resolve().parent
source = (args.source or root).resolve() / "src"
(root / "build").mkdir(exist_ok=True)
native = subprocess.run(["uname", "-m"], check=True, capture_output=True, text=True).stdout.strip()
failures = []
for arch in args.arch or [native]:
    binary = root / f"build/DyingWindowTests-{arch}"
    shim = [] if "liveWindow" in (source / "BridgePrivate.h").read_text() else ["-include", str(root / "tests/DyingWindowBaseline.h")]
    subprocess.run([
        "xcrun", "clang++", "-arch", arch, "-std=c++17", "-fobjc-arc", "-O2", "-Wall", "-Wextra", "-Werror", *shim, "-I", str(source),
        str(root / "tests/DyingWindowTests.mm"), *(str(source / f"{name}.mm") for name in (
            "Session", "Grid", "Bridge", "GridNative", "NativeLayout", "DrawnText", "InternalForms", "InternalTable", "MessageDialogs", "ProgressWindows",
            "QueryEditor", "QuickReport", "OrderByEditor", "FormulaEditor", "GenericForms", "FormCatalog", "Activation", "LightAnswers", "FormRecords") if (source / f"{name}.mm").exists()),
        "-framework", "CoreText", "-framework", "QuartzCore", "-framework", "Cocoa", "-lz", "-o", str(binary)], check=True)
    print(f"Built {binary.name}")
    if not args.run:
        continue
    light = [["light"]] if (source / "LightAnswers.mm").exists() and not args.expect_abort else []
    for case in [[name] for name in CASES] + light + [["offmain"]] + [["churn", str(args.churn)]] * (args.repeat if args.churn else 0):
        for attempt in range(6):  # 75: AppKit kept the window, so the case never ran.
            result = subprocess.run([str(binary), *case], capture_output=True, text=True, timeout=600)
            if result.returncode != 75:
                break
        reason = next((line for line in result.stderr.splitlines() if "weak reference" in line or line.startswith("FAIL")), "")
        aborted = result.returncode == -signal.SIGABRT and "Cannot form weak reference" in result.stderr
        good = aborted if args.expect_abort else result.returncode == 0
        print(f"{'ok  ' if good else 'FAIL'} {arch} {' '.join(case)}: exit {result.returncode} {reason}")
        if case[0] == "offmain":
            print("     " + "\n     ".join(line for line in result.stderr.splitlines() if "main" in line))
        if not good:
            failures.append((arch, case))
sys.exit(1 if failures else 0)
