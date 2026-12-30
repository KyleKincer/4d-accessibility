#!/usr/bin/env python3
"""Run the bridge's stability cases, each in a process of its own. No 4D is needed.

--source builds another checkout's src/ with these tests, to show what a case did there."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import zipfile

CASES = ["draws", "layouts", "request", "settable", "archive", "exception", "names", "reopen", "redraws", "grid", "press", "modal", "retry", "gone", "replaced", "pending", "project"]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--case", action="append", choices=CASES)
parser.add_argument("--arch", action="append", choices=["arm64", "x86_64"], help="default: this Mac's own")
parser.add_argument("--source", type=Path, help="another checkout to build src/ from")
args = parser.parse_args()
root = Path(__file__).resolve().parent
source = (args.source or root).resolve() / "src"
folder = root / "build/stability"
folder.mkdir(parents=True, exist_ok=True)
archive = folder / "malformed.4DZ"
with zipfile.ZipFile(archive, "w") as z:
    z.writestr("Project/Sources/Forms/form.4DForm", "{}")
    z.writestr("Project/Sources/Forms/Real/form.4DForm", json.dumps({"pages": [None, {"objects": {"go": {"type": "button", "width": None}}}]}))
defines = ["-DAXB_HAS_DELIVER"] if "AXBDeliverOnMain" in (source / "Activation.h").read_text() else []
failures = []
for arch in args.arch or [subprocess.run(["uname", "-m"], check=True, capture_output=True, text=True).stdout.strip()]:
    host = folder / f"StabilityHost-{arch}.dylib"
    subprocess.run(["xcrun", "clang", "-arch", arch, "-dynamiclib", str(root / "tests/StabilityHost.c"), "-framework", "CoreText", "-framework", "CoreFoundation",
                    "-install_name", str(host), "-o", str(host)], check=True)
    binary = folder / f"StabilityTests-{arch}"
    subprocess.run([
        "xcrun", "clang++", "-arch", arch, "-std=c++17", "-fobjc-arc", "-O2", "-Wall", "-Wextra", "-Werror", *defines, "-I", str(source),
        str(root / "tests/StabilityTests.mm"), *(str(source / f"{name}.mm") for name in (
            "Session", "Grid", "Bridge", "GridNative", "NativeLayout", "DrawnText", "InternalForms", "InternalTable", "MessageDialogs", "ProgressWindows",
            "QueryEditor", "QuickReport", "OrderByEditor", "FormulaEditor", "GenericForms", "FormCatalog", "Activation", "LightAnswers", "FormRecords") if (source / f"{name}.mm").exists()), str(host),
        "-framework", "CoreText", "-framework", "QuartzCore", "-framework", "Cocoa", "-lz", "-o", str(binary)], check=True)
    for case in args.case or CASES:
        try:
            result = subprocess.run([str(binary), case], capture_output=True, text=True, timeout=120, env={**os.environ, "AXB_TEST_MALFORMED_ARCHIVE": str(archive)})
            code, lines = result.returncode, result.stdout.splitlines() + result.stderr.splitlines()
        except subprocess.TimeoutExpired:
            code, lines = "timeout", []
        detail = "; ".join(l for l in lines if not l.startswith("PASS"))[:400]
        print(f"{'ok  ' if code == 0 else 'FAIL'} {arch} {case}: exit {code} {detail}", flush=True)
        if code != 0:
            failures.append((arch, case))
sys.exit(1 if failures else 0)
