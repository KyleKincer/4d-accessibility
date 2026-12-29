#!/usr/bin/env python3
"""Measure what the bridge costs an application that does not use assistive technology.

Builds one compiled project per variant and runs the same script in each:

- none: no plugin, no component and no lifecycle area;
- plugin: the plugin and component installed, forms without a lifecycle area;
- area: the plugin, the component and a lifecycle area in every form, as the installer adds it.

The project opens a small dialog five times and a large form three times, timing each until 4D
first runs its timer. It then leaves the large form idle with a one-second timer, for its CPU
time; idle with a one-tick timer; and scrolling its list box each tick. The one-tick timer
records how long the form's process waited between ticks: work on that process, such as the
bridge's polling, delays the next tick and so the user's next event. CPU time and memory are
read from outside.

With --check, a second project measures what an in-memory list cannot: a list box on 4D Server's
records, on a remote client of a local 4D Server. See server_list_fixture.py.

With --wake, an accessibility client reads the whole window before the idle and scroll phases,
as VoiceOver would when it enters the window.
"""

import argparse
import json
import os
from pathlib import Path
import plistlib
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
import uuid

from build_component import BUILD, PACKAGE, ROOT, literal, project_at, run_utility, sha, verify_package
from install_host_methods import main as install

sys.path.insert(0, str(ROOT / "tests"))
import mac_ax as ax
from fixture_desktop import wait_for_start

APPLICATION = Path("/Applications/4D/4D.app/Contents/MacOS/4D")
ROWS = 2000

STARTUP = """var $data; $results : Object
var $i; $window; $started : Integer
var $phase : Text
ON ERR CALL("CostError")
CostMark("started")
$results:=New object("compiled"; Is compiled mode; "opens"; New collection; "phases"; New object)
For ($i; 1; 5)
 $data:=New object("duration"; 500; "phase"; "")
 $started:=Milliseconds
 $window:=Open form window("Small"; Plain form window)
 DIALOG("Small"; $data)
 CLOSE WINDOW($window)
 $results.opens.push(New object("form"; "Small"; "shown"; $data.shown-$started; "loaded"; $data.loaded-$started; "closed"; Milliseconds-$started-$data.duration))
End for
For ($i; 1; 3)
 $data:=CostData(500; "")
 $started:=Milliseconds
 $window:=Open form window("Large"; Plain form window)
 DIALOG("Large"; $data)
 CLOSE WINDOW($window)
 $results.opens.push(New object("form"; "Large"; "shown"; $data.shown-$started; "loaded"; $data.loaded-$started; "closed"; Milliseconds-$started-$data.duration))
End for
For each ($phase; New collection("quiet"; "idle"; "scroll"))
 $data:=CostData(Num(File("/RESOURCES/duration.txt").getText()); $phase)
 $window:=Open form window("Large"; Plain form window)
 DIALOG("Large"; $data)
 CLOSE WINDOW($window)
 $results.phases[$phase]:=New object("gaps"; $data.gaps; "ticks"; $data.gaps.length)
End for each
File("/RESOURCES/results.json").setText(JSON Stringify($results))
CostMark("done")
QUIT 4D
"""

DATA = """#DECLARE($duration : Integer; $phase : Text) -> $data : Object
var $i : Integer
$data:=New object("duration"; $duration; "phase"; $phase; "rows"; New collection; "note"; "Readable note text.")
For ($i; 1; """ + str(ROWS) + """)
 $data.rows.push(New object("name"; "Row "+String($i); "amount"; String($i*3); "state"; Choose($i%2=0; "Open"; "Closed")))
End for
"""

FORM_METHOD = """var $now : Integer
Case of
 : (Form event code=On Load)
  Form.loaded:=Milliseconds
  Form.gaps:=New collection
  Form.row:=1
  // While the runner reads the window, tick often to see its go file; then the phase's timer.
  SET TIMER(1)
 : (Form event code=On Timer)
  $now:=Milliseconds
  If (Form.shown=Null)
   If (Form.phase="")
    Form.shown:=$now
   Else
    If (Form.waiting=Null)
     Form.waiting:=True
     CostMark(Form.phase)
    End if
    // The runner may read the window with an accessibility client first. Wait between
    // events, never in a loop: the bridge's own work runs on this process and must not
    // be blocked while the client reads.
    If (Not(File("/RESOURCES/go-"+Form.phase+".txt").exists))
     return
    End if
    Form.shown:=Milliseconds
    $now:=Form.shown
    SET TIMER(Choose(Form.phase="quiet"; 60; 1))
   End if
  Else
   Form.gaps.push($now-Form.last)
  End if
  Form.last:=$now
  If (Form.phase="scroll")
   Form.row:=Choose(Form.row>(""" + str(ROWS) + """-40); 1; Form.row+20)
   OBJECT SET SCROLL POSITION(*; "Rows"; Form.row; *)
  End if
  If (($now-Form.shown)>=Form.duration)
   If (Form.phase#"")
    CostMark(Form.phase+"-done")
   End if
   CANCEL
  End if
End case
"""


def form(objects, width, height):
    return {"windowTitle": "AXB cost", "width": width, "height": height, "method": "CostForm",
            "events": ["onLoad", "onTimer"], "pages": [None, {"objects": objects}]}


def small_form():
    objects = {
        "NameLabel": {"type": "text", "text": "Name", "left": 20, "top": 20, "width": 80, "height": 17},
        "Name": {"type": "input", "dataSource": "Form.name", "left": 110, "top": 18, "width": 200, "height": 20},
        "Active": {"type": "checkbox", "text": "Active", "dataSource": "Form.active", "left": 110, "top": 50, "width": 120, "height": 20},
        "Cancel": {"type": "button", "text": "Cancel", "action": "cancel", "left": 130, "top": 90, "width": 90, "height": 28},
        "OK": {"type": "button", "text": "OK", "action": "accept", "left": 230, "top": 90, "width": 90, "height": 28},
    }
    return form(objects, 340, 130)


def large_form():
    objects = {}
    for index in range(600):
        objects[f"Item{index:03}"] = {"type": "button", "text": str(index), "left": 10 + (index % 20) * 43,
                                      "top": 10 + (index // 20) * 20, "width": 40, "height": 18, "fontSize": 9}
    objects["Note"] = {"type": "input", "dataSource": "Form.note", "left": 10, "top": 620, "width": 400, "height": 20}
    objects["Rows"] = {
        "type": "listbox", "listboxType": "collection", "dataSource": "Form.rows", "left": 10, "top": 650,
        "width": 860, "height": 300, "scrollbarVertical": "visible",
        "columns": [{"name": c, "dataSource": "This." + c, "width": 280, "header": {"name": c + "Header", "text": c.title()}}
                    for c in ("name", "amount", "state")],
    }
    objects["Close"] = {"type": "button", "text": "Close", "action": "cancel", "left": 770, "top": 960, "width": 100, "height": 28}
    return form(objects, 885, 1000)


def prepare(server, variant, duration, *, name="cost", startup=STARTUP, extra_methods=None, forms=None):
    """A compiled project for one variant. Other tests pass their own startup, methods and forms."""
    fixture = BUILD / f"{name}-{variant}"
    if fixture.exists():
        fixture.rename(BUILD / (f"{name}-{variant}-previous-" + uuid.uuid4().hex))
    project = project_at(fixture, "Cost")
    sources = fixture / "Project/Sources"
    methods = sources / "Methods"
    (fixture / "Plugins").mkdir()
    (fixture / "Components").mkdir()
    if variant != "none":
        shutil.copytree(PACKAGE, fixture / "Components/AccessibilityBridge.4dbase")
        shutil.copytree(BUILD / "AccessibilityBridge.bundle", fixture / "Plugins/AccessibilityBridge.bundle")
    (sources / "DatabaseMethods").mkdir()
    (sources / "DatabaseMethods/onStartup.4dm").write_text(startup)
    (methods / "CostData.4dm").write_text(DATA)
    (methods / "CostForm.4dm").write_text(FORM_METHOD)
    (methods / "CostMark.4dm").write_text('#DECLARE($phase : Text)\nFile("/RESOURCES/mark.json").setText(JSON Stringify(New object("phase"; $phase; "at"; Milliseconds)))\n')
    (methods / "CostError.4dm").write_text('File("/RESOURCES/error.json").setText(JSON Stringify(New object("error"; Error; "method"; Error method; "line"; Error line)))\nQUIT 4D\nABORT\n')
    (methods / "Compiler_Cost.4dm").write_text("C_LONGINT(CostData; $1)\nC_TEXT(CostData; $2)\nC_OBJECT(CostData; $0)\nC_TEXT(CostMark; $1)\n")
    for method, text in (extra_methods or {}).items():
        (methods / f"{method}.4dm").write_text(text)
    for form_name, definition in {"Small": small_form(), "Large": large_form(), **(forms or {})}.items():
        (sources / "Forms" / form_name).mkdir(parents=True)
        (sources / "Forms" / form_name / "form.4DForm").write_text(json.dumps(definition, indent=2) + "\n")
    if variant in ("plugin", "area"):
        install(["--project-dir", str(project.parent), *(["--all-forms"] if variant == "area" else [])])
    (fixture / "Resources").mkdir(exist_ok=True)
    (fixture / "Resources/duration.txt").write_text(str(duration))
    info = plistlib.loads((server / "Contents/Info.plist").read_bytes())
    with tempfile.TemporaryDirectory(prefix="cost-compile-", dir=BUILD) as temporary:
        driver = Path(temporary)
        project_at(driver, "Driver")
        result = run_utility(server / "Contents/MacOS" / info["CFBundleExecutable"], driver,
            '$options:=New object("targets"; New collection("arm64_macOS_lib"; "x86_64_generic"); "typeInference"; "none")\n'
            f'$options.plugins:=Folder({literal(fixture / "Plugins")})\n' +
            ('$options.components:=New collection\n' if variant == "none" else
             f'$options.components:=New collection(File({literal(fixture / "Components/AccessibilityBridge.4dbase/AccessibilityBridge.4DZ")}))\n') +
            f'$result:=Compile project(File({literal(project)}); $options)', 120)
    # Warnings, such as a host method overriding the component's of the same name, do not fail it.
    if not (result.get("success") is True and not [e for e in result.get("errors") or [] if e.get("isError", True)]):
        print(json.dumps(result, indent=2))
        raise SystemExit(f"FAIL: {variant} compilation")
    return fixture, project


def cpu_seconds(pid):
    value = subprocess.check_output(["ps", "-o", "time=", "-p", str(pid)], text=True).strip()
    minutes, seconds = value.split(":")
    return int(minutes) * 60 + float(seconds)


def rss_megabytes(pid):
    return int(subprocess.check_output(["ps", "-o", "rss=", "-p", str(pid)], text=True).strip()) / 1024


def children(element):
    """An element's children as a client reads a long array: its count, then slices."""
    try:
        total = element.count("AXChildren")
        result = []
        for index in range(0, total, 500):
            result.extend(x for x in (element.slice("AXChildren", index, min(500, total - index)) or []) if isinstance(x, ax.Element))
        return result
    except RuntimeError:
        # Replaced while it was read, as the first read's wake does. wake_read reads the window
        # again until two reads agree.
        return []


READ_LIMIT = 100000


def read_tree(element, depth=0, limit=READ_LIMIT):
    """Read every element as an assistive client would: role, title, value and children.

    Stops at `limit` elements; a count at the limit means the read was not whole."""
    count = 1
    for name in ("AXRole", "AXTitle", "AXDescription", "AXValue"):
        element.read(name)
    for child in children(element) if depth < 40 else []:
        count += read_tree(child, depth + 1, limit - count)
        if count >= limit:
            break
    return count


def read_window(pid):
    app = ax.application(pid)
    return sum(read_tree(w) for w in app.read("AXWindows") or [])


def wake_read(pid, timeout=120):
    """Read the whole window as an assistive client entering it would, until the tree settles.

    The first read wakes a dormant process, which publishes its forms shortly after. Reads repeat
    until two give the same element count. wakeSeconds is the time from the first read until the
    tree has been read whole and settled; fullReadSeconds is how long that last whole read took."""
    started = time.monotonic()
    previous, reads = None, 0
    while True:
        began = time.monotonic()
        count = read_window(pid)
        took = time.monotonic() - began
        reads += 1
        if count >= READ_LIMIT:
            raise AssertionError(f"The window has more than {READ_LIMIT} elements: a whole read is not measured")
        if count == previous and count > 20:
            return {"wakeElements": count, "wakeSeconds": round(time.monotonic() - started, 2),
                    "fullReadSeconds": round(took, 2), "wakeReads": reads}
        if time.monotonic() - started > timeout:
            return {"wakeElements": count, "wakeSeconds": round(time.monotonic() - started, 2),
                    "fullReadSeconds": round(took, 2), "wakeReads": reads, "wakeSettled": False}
        previous = count
        time.sleep(0.3)


def find_role(element, role, depth=0, title=None):
    if element.read("AXRole") == role and (title is None or title in (element.read("AXTitle"), element.read("AXDescription"))):
        return element
    if depth > 12:
        return None
    for child in children(element) if element.read("AXRole") != "AXTable" else []:
        found = find_role(child, role, depth + 1, title)
        if found is not None:
            return found
    return None


def probe_latency(pid):
    """Per-action latency an assistive client sees on the woken form: attribute reads on a
    button and a grid cell, AXPress on a button, and how long an off-screen grid row takes to
    show its value once asked for."""
    app = ax.application(pid)
    window = (app.read("AXWindows") or [None])[0]
    result = {}
    if window is None:
        return result
    button = find_role(window, "AXButton", title="7")
    table = find_role(window, "AXTable")
    reads = []
    if button is not None:
        for _ in range(40):
            began = time.perf_counter()
            button.read("AXTitle"); button.read("AXFrame"); button.read("AXEnabled")
            reads.append((time.perf_counter() - began) * 1000 / 3)
        presses, errors = [], 0
        for _ in range(5):
            began = time.perf_counter()
            errors += button.press() != 0
            presses.append((time.perf_counter() - began) * 1000)
            time.sleep(0.2)
        result["pressMs"] = round(statistics.median(presses), 1)
        result["pressMaxMs"] = round(max(presses), 1)
        result["pressErrors"] = errors
    if table is not None:
        result["gridRows"] = table.count("AXRows")
        began = time.perf_counter()
        rows = table.slice("AXRows", 0, 1)
        result["gridRowsSliceMs"] = round((time.perf_counter() - began) * 1000, 1)
        target = min(1500, max(0, result["gridRows"] - 1))
        if result["gridRows"]:
            cell = table.cell(0, target)
            content = (cell.read("AXChildren") or [cell])[0] if cell is not None else None
            if content is not None:
                for _ in range(40):
                    began = time.perf_counter()
                    content.read("AXRole"); content.read("AXFrame")
                    reads.append((time.perf_counter() - began) * 1000 / 2)
                began = time.monotonic()
                value = None
                while time.monotonic() - began < 30:
                    value = content.read("AXValue")
                    if value == f"Row {target + 1}":
                        break
                    time.sleep(0.01)
                result["offscreenCellValue"] = value
                result["offscreenCellMs"] = round((time.monotonic() - began) * 1000)
                # The value is the row's own, not a neighbour's or a placeholder.
                result["offscreenCellCorrect"] = int(value == f"Row {target + 1}")
            selection = table.read("AXSelectedRows")
            result["gridSelectionReadable"] = selection is not None
    if reads:
        ordered = sorted(reads)
        result["attributeReadMs"] = round(statistics.median(ordered), 2)
        result["attributeReadP95Ms"] = round(ordered[int(len(ordered) * 0.95)], 2)
    return result


def gap_summary(gaps):
    ordered = sorted(gaps)
    return {
        "ticks": len(gaps),
        "medianMs": statistics.median(ordered),
        "p99Ms": ordered[min(len(ordered) - 1, int(len(ordered) * 0.99))],
        "maxMs": ordered[-1],
        "over50Ms": sum(1 for g in gaps if g > 50),
        "over100Ms": sum(1 for g in gaps if g > 100),
    }


def run(fixture, project, variant, wake, intel):
    resources = fixture / "Resources"
    for name in ("mark.json", "results.json", "error.json", "go-quiet.txt", "go-idle.txt", "go-scroll.txt"):
        (resources / name).unlink(missing_ok=True)
    command = [str(APPLICATION), "--project", str(project), "--dataless", "--opening-mode", "compiled", "--webadmin-auto-start", "false"]
    if intel:
        command = ["arch", "-x86_64", *command]
    log = (BUILD / f"cost-{variant}.log").open("w")
    launched = time.monotonic()
    process = subprocess.Popen(command, stdout=log, stderr=log)
    report = {"variant": variant, "wake": wake, "intel": intel, "phases": {}}

    def mark():
        try:
            return json.loads((resources / "mark.json").read_text(encoding="utf-8-sig"))["phase"]
        except (OSError, ValueError, KeyError):
            return None

    def wait_mark(expected, timeout):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if (resources / "error.json").exists():
                raise AssertionError((resources / "error.json").read_text())
            # The last phase's end mark is soon replaced by "done", and 4D quits: either counts.
            current = mark()
            if current == expected or (expected == "scroll-done" and current == "done"):
                return
            if process.poll() is not None and expected != "done":
                raise AssertionError(f"4D exited early: {process.returncode}")
            time.sleep(0.02)
        raise AssertionError(f"Timed out waiting for {expected}")

    try:
        wait_for_start(process, project, lambda: mark() is not None, BUILD, timeout=120, awake=wake)
        report["startupSeconds"] = round(time.monotonic() - launched, 2)
        for phase in ("quiet", "idle", "scroll"):
            wait_mark(phase, 120)
            if wake:
                report["phases"].setdefault(phase, {}).update(wake_read(process.pid))
                if phase == "quiet" and os.environ.get("AXB_COST_PROBE", "1") == "1":
                    report["latency"] = probe_latency(process.pid)
                time.sleep(1)
            before = cpu_seconds(process.pid)
            began = time.monotonic()
            (resources / f"go-{phase}.txt").write_text("go")
            wait_mark(phase + "-done", 300)
            elapsed = time.monotonic() - began
            spent = cpu_seconds(process.pid) - before
            report["phases"].setdefault(phase, {}).update({
                "cpuPercent": round(100 * spent / elapsed, 1), "seconds": round(elapsed, 1), "rssMB": round(rss_megabytes(process.pid))})
        process.wait(timeout=60)
    finally:
        if process.poll() is None:
            process.terminate()
            process.wait(timeout=30)
        log.close()
    results = json.loads((resources / "results.json").read_text(encoding="utf-8-sig"))
    report["compiled"] = results["compiled"]
    for name in ("Small", "Large"):
        opens = [o for o in results["opens"] if o["form"] == name]
        report[f"open{name}Ms"] = {"median": statistics.median(o["shown"] for o in opens),
                                   "max": max(o["shown"] for o in opens), "runs": [o["shown"] for o in opens]}
        report[f"close{name}Ms"] = statistics.median(o["closed"] for o in opens)
    for phase in ("idle", "scroll"):
        report["phases"][phase].update(gap_summary(results["phases"][phase]["gaps"]))
    return report


def measure(fixture, project, variant, wake, intel):
    report = run(fixture, project, variant, wake, intel)
    report["nativeSha256"] = None if variant == "none" else sha(fixture / "Plugins/AccessibilityBridge.bundle/Contents/MacOS/AccessibilityBridge")
    report["componentSha256"] = None if variant == "none" else sha(fixture / "Components/AccessibilityBridge.4dbase/AccessibilityBridge.4DZ")
    return report


def check(args, server):
    """Run every mode in the budget and judge each against it; optionally write the receipt."""
    sys.path.insert(0, str(ROOT / "ci"))
    import perf_gate
    import server_list_fixture
    budget = json.loads(args.budget.read_text())
    repeat = max(args.repeat, budget.get("minimumRuns", 1))
    names = args.mode or list(budget["modes"])
    unknown = sorted(set(names) - set(budget["modes"]))
    if unknown:
        raise SystemExit("Unknown budget modes: " + ", ".join(unknown))
    if any(budget["modes"][n]["wake"] for n in names) and not ax.trusted():
        raise SystemExit("--check needs Accessibility permission for its active modes")
    # The receipt names this source: the packages measured must have been built from it.
    sys.path.insert(0, str(ROOT))
    from package_release import verify_inputs
    try:
        verify_inputs()
    except (ValueError, KeyError, OSError) as error:
        raise SystemExit(f"Build the plugin and component from this source first: {error}")
    source_before = perf_gate.source_hash()
    fixtures, results = {}, {}
    for name in names:
        mode = budget["modes"][name]
        if mode["variant"] not in fixtures:
            fixtures[mode["variant"]] = (server_list_fixture.prepare(server) if mode["variant"] == "server-list" else
                                         prepare(server, mode["variant"], budget.get("duration", args.duration)))
        fixture, project = fixtures[mode["variant"]]
        reports = []
        for attempt in range(repeat):
            if mode["variant"] == "server-list":
                report = {"server": server_list_fixture.measure(server, fixture, project, seconds=mode["seconds"], intel=args.intel),
                          "nativeSha256": sha(fixture / "Plugins/AccessibilityBridge.bundle/Contents/MacOS/AccessibilityBridge"),
                          "componentSha256": sha(fixture / "Components/AccessibilityBridge.4dbase/AccessibilityBridge.4DZ")}
            else:
                report = measure(fixture, project, mode["variant"], mode["wake"], args.intel)
            report["attempt"] = attempt + 1
            print(json.dumps({"mode": name, **report}), flush=True)
            reports.append(report)
        passed, rows = perf_gate.judge(mode, reports)
        results[name] = {"variant": mode["variant"], "wake": mode["wake"], "passed": passed, "metrics": rows, "runs": reports}
    print()
    print(f"{'mode':<14} {'metric':<32} {'median':>10} {'limit':>12}  result")
    for name, result in results.items():
        for row in result["metrics"]:
            limit = (f"<= {row['max']}" if "max" in row else "") + (f" >= {row['min']}" if "min" in row else "")
            print(f"{name:<14} {row['metric']:<32} {str(row['median']):>10} {limit:>12}  {'ok' if row['passed'] else 'OVER BUDGET'}")
    # The verdict is on the modes that ran; a receipt, below, needs every one.
    passed = all(r["passed"] for r in results.values())
    if args.receipt:
        if set(names) != set(budget["modes"]):
            raise SystemExit("A receipt needs every budget mode; drop --mode")
        info = plistlib.loads((APPLICATION.parents[1] / "Info.plist").read_bytes())
        if perf_gate.source_hash() != source_before:
            raise SystemExit("The source changed while it was measured; no receipt written")
        receipt = {
            "passed": passed,
            "sourceSha256": source_before,
            "budgetSha256": perf_gate.budget_hash(args.budget),
            "commit": subprocess.run(["git", "rev-parse", "HEAD"], cwd=ROOT, capture_output=True, text=True).stdout.strip(),
            "checkedAt": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
            "application": f"4D {info.get('CFBundleShortVersionString', '?')} ({'Rosetta' if args.intel else subprocess.check_output(['uname', '-m'], text=True).strip()})",
            "macOS": subprocess.check_output(["sw_vers", "-productVersion"], text=True).strip(),
            "modes": {name: {k: v for k, v in r.items() if k != "runs"} | {"runs": [
                {key: run.get(key) for key in ("attempt", "phases", "latency", "server", "openLargeMs", "startupSeconds", "nativeSha256", "componentSha256")}
                for run in r["runs"]]} for name, r in results.items()},
        }
        perf_gate.RECEIPT.write_text(json.dumps(receipt, indent=1) + "\n")
        print(f"\nWrote {perf_gate.RECEIPT.relative_to(ROOT)}; commit it with the source it measured.")
    print("PASS: within the performance budget" if passed else "FAIL: over the performance budget")
    return 0 if passed else 1


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--server", required=True, type=Path)
    parser.add_argument("--variant", choices=("none", "dropin", "plugin", "area"), action="append",
                        help="none: no bridge; dropin: plugin and compiled component only, no host methods or areas; "
                             "plugin: host methods, no areas; area: host methods and an area in every form")
    parser.add_argument("--duration", type=int, default=30000, help="Milliseconds of each idle and scroll phase")
    parser.add_argument("--wake", action="store_true", help="Read each window with an accessibility client first")
    parser.add_argument("--intel", action="store_true", help="Run 4D under Rosetta")
    parser.add_argument("--repeat", type=int, default=1)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--check", action="store_true", help="Run every mode in the budget and fail when a median is over its limit")
    parser.add_argument("--budget", type=Path, default=ROOT / "performance-budget.json")
    parser.add_argument("--mode", action="append", help="With --check, only this budget mode (repeatable)")
    parser.add_argument("--receipt", action="store_true", help="With --check, write validation/performance-receipt.json for the release gate")
    args = parser.parse_args()
    if not args.check and not args.variant:
        parser.error("Give --variant, or --check")
    if args.receipt and not args.check:
        parser.error("--receipt needs --check")
    if any(subprocess.run(["pgrep", "-x", name], capture_output=True).returncode == 0 for name in ("4D", "4D Server")):
        parser.error("Close 4D and 4D Server before measuring")
    if args.wake and not ax.trusted():
        parser.error("--wake needs Accessibility permission")
    verify_package(PACKAGE)
    server = args.server.expanduser().resolve()
    if args.check:
        sys.exit(check(args, server))
    reports = []
    for variant in args.variant:
        fixture, project = prepare(server, variant, args.duration)
        for attempt in range(args.repeat):
            report = measure(fixture, project, variant, args.wake, args.intel)
            report["attempt"] = attempt + 1
            print(json.dumps(report), flush=True)
            reports.append(report)
    if args.output:
        args.output.write_text(json.dumps(reports, indent=2) + "\n")


if __name__ == "__main__":
    main()
