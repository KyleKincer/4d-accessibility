#!/usr/bin/env python3
"""Open and close a dialog many times in real 4D while another window stays open and is read.

A window that 4D has closed can stay reachable from its views while it is being deallocated. The
bridge must not make a weak reference to it, which ends the process: "Cannot form weak reference
to instance ... in the process of deallocation". This runs a compiled drop-in project: a main
window with a tab control and a drop-down list that keep redrawing, and a second process that
opens and closes a dialog with tabs, a drop-down list, a list box and subforms. An accessibility
client wakes the bridge, then keeps reading the windows.

--kit runs a released kit's plugin and component instead of this checkout's build. --variant none
runs the same project with no bridge, for 4D's own behavior: AppKit can abort the same way there.
"""
import argparse
import json
import os
from pathlib import Path
import plistlib
import pwd
import shutil
import subprocess
import sys
import threading
import time

import measure_cost
from build_component import BUILD, ROOT, sha

sys.path.insert(0, str(ROOT / "tests"))
import mac_ax as ax
from fixture_desktop import wait_for_start

REPORTS = Path(pwd.getpwuid(os.getuid()).pw_dir) / "Library/Logs/DiagnosticReports"
DIALOG = "Churn shipping options"
STARTUP = """var $process : Integer
ON ERR CALL("CostError")
$process:=New process("ChurnMain"; 0; "Main window")
$process:=New process("ChurnDialogs"; 0; "Dialogs")
"""
MAIN = """var $window : Integer
var $data : Object
ON ERR CALL("CostError")
$data:=New object("tab"; New object("values"; New collection("Quotes"; "Orders"; "Notes"); "index"; 0); "choice"; New object("values"; New collection("Open"; "Closed"; "All"); "index"; 0); "ticks"; 0)
$window:=Open form window("ChurnMain"; Plain form window; 40; 60)
DIALOG("ChurnMain"; $data)
CLOSE WINDOW($window)
// 4D asks before it quits while another process still runs, and that one takes a while to end: it
// first disposes of every window the method left open.
While (Process number("Dialogs")#0)
 DELAY PROCESS(Current process; 10)
End while
DELAY PROCESS(Current process; 60)
CostMark("done")
QUIT 4D
"""
MAIN_FORM = """Case of
 : (Form event code=On Load)
  SET TIMER(1)
  CostMark("started")
 : (Form event code=On Timer)
  Form.ticks:=Form.ticks+1
  Form.tab.index:=Form.ticks%3
  Form.choice.index:=Form.ticks%3
  Form.tab:=Form.tab
  Form.choice:=Form.choice
  REDRAW WINDOW
  If (File("/RESOURCES/close.txt").exists)
   CANCEL
  End if
End case
"""
DIALOGS = """var $window; $index; $count; $kind : Integer
var $data : Object
ON ERR CALL("CostError")
While (Not(File("/RESOURCES/go.txt").exists))
 DELAY PROCESS(Current process; 10)
End while
$count:=Num(File("/RESOURCES/count.txt").getText())
For ($index; 1; $count)
 $data:=New object("ticks"; 0; "limit"; Num(File("/RESOURCES/ticks.txt").getText()); "address"; New object("name"; "Ada"; "city"; "Lyon"); "tab"; New object("values"; New collection("Address"; "Method"); "index"; 0); "method"; New object("values"; New collection("Ground"; "Air"); "index"; 0); "rows"; New collection(New object("name"; "Ground"); New object("name"; "Air")))
 // The last dialogs stay open for three seconds, long enough to be described.
 If ($index>($count-3))
  $data.limit:=180
 End if
 $kind:=Choose($index%2=0; Movable form dialog box; Plain form window)
 $window:=Open form window("ChurnShip"; $kind; 400+(($index%5)*10); 200)
 DIALOG("ChurnShip"; $data)
 // Releases the window at once, from this process. A window left open is only disposed of when the
 // process ends, and 0.42.2 and 0.43.0 survive that.
 CLOSE WINDOW($window)
 File("/RESOURCES/progress.txt").setText(String($index))
End for
File("/RESOURCES/close.txt").setText("close")
"""
SHIP_FORM = """Case of
 : (Form event code=On Load)
  SET TIMER(1)
 : (Form event code=On Timer)
  Form.ticks:=Form.ticks+1
  Form.tab.index:=Form.ticks%2
  Form.tab:=Form.tab
  If (Form.ticks>=Form.limit)
   ACCEPT
  End if
End case
"""


def forms():
    events = {"events": ["onLoad", "onTimer"]}
    main = {"windowTitle": "Churn main", "width": 340, "height": 260, "method": "ChurnMainForm", **events, "pages": [None, {"objects": {
        "tabs": {"type": "tab", "dataSource": "Form.tab", "left": 10, "top": 10, "width": 300, "height": 24},
        "choice": {"type": "dropdown", "dataSource": "Form.choice", "left": 10, "top": 50, "width": 160, "height": 22},
        "note": {"type": "input", "dataSource": "Form.note", "left": 10, "top": 90, "width": 200, "height": 20}}}]}
    ship = {"windowTitle": DIALOG, "width": 420, "height": 300, "method": "ChurnShipForm", **events, "pages": [None, {"objects": {
        "tabs": {"type": "tab", "dataSource": "Form.tab", "left": 10, "top": 10, "width": 300, "height": 24},
        "address": {"type": "subform", "detailForm": "ChurnAddress", "dataSource": "Form.address", "left": 10, "top": 45, "width": 200, "height": 90},
        "billing": {"type": "subform", "detailForm": "ChurnAddress", "dataSource": "Form.address", "left": 215, "top": 45, "width": 200, "height": 90},
        "method": {"type": "dropdown", "dataSource": "Form.method", "left": 10, "top": 145, "width": 160, "height": 22},
        "rates": {"type": "listbox", "listboxType": "collection", "dataSource": "Form.rows", "left": 10, "top": 175, "width": 300, "height": 80,
                  "columns": [{"name": "rate", "dataSource": "This.name", "width": 280, "header": {"name": "rateHeader", "text": "Rate"}}]},
        "ok": {"type": "button", "text": "OK", "action": "accept", "left": 320, "top": 262, "width": 80, "height": 26}}}]}
    address = {"width": 200, "height": 90, "destination": "detailScreen", "pages": [None, {"objects": {
        "name": {"type": "input", "dataSource": "Form.name", "left": 0, "top": 0, "width": 180, "height": 20},
        "city": {"type": "input", "dataSource": "Form.city", "left": 0, "top": 30, "width": 180, "height": 20},
        "home": {"type": "checkbox", "text": "Residential", "left": 0, "top": 60, "width": 150, "height": 20}}}]}
    return {"ChurnMain": main, "ChurnShip": ship, "ChurnAddress": address}


def crash_report(pid, since):
    """What macOS recorded for this process: the runtime's message and the crashed thread's top frames."""
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline:
        for path in sorted(REPORTS.glob("4D-*.ips"), key=lambda p: p.stat().st_mtime, reverse=True):
            if path.stat().st_mtime < since:
                break
            try:
                body = json.loads(path.read_text().split("\n", 1)[1])
            except (ValueError, IndexError):
                continue
            if body.get("pid") != pid:
                continue
            images = body["usedImages"]
            thread = next(t for t in body["threads"] if t.get("triggered"))
            return {"file": path.name, "signal": body["exception"].get("signal"), "translated": body.get("translated"),
                    "frames": [f"{images[f['imageIndex']].get('name')} {f.get('symbol', hex(f['imageOffset']))}+{f.get('symbolLocation', 0)}"
                               for f in thread["frames"][:18]],
                    "bridge": any(images[f["imageIndex"]].get("name") == "AccessibilityBridge" for f in thread["frames"])}
        time.sleep(1)
    return None


def run(fixture, project, args):
    resources = fixture / "Resources"
    for name in ("mark.json", "error.json", "progress.txt", "go.txt", "close.txt"):
        (resources / name).unlink(missing_ok=True)
    (resources / "count.txt").write_text(str(args.count))
    (resources / "ticks.txt").write_text(str(args.ticks))
    command = [str(measure_cost.APPLICATION), "--project", str(project), "--dataless", "--opening-mode", "compiled", "--webadmin-auto-start", "false"]
    if args.intel:
        command = ["arch", "-x86_64", *command]
    log = BUILD / "window-churn.log"
    since, began, hung = time.time(), time.monotonic(), False
    with log.open("w") as out:
        process = subprocess.Popen(command, stdout=out, stderr=out)
        stop, reads, described = threading.Event(), [0], [False]

        def finishing():
            """The last dialogs, which stay open for three seconds, are up."""
            try:
                return int((resources / "progress.txt").read_text(encoding="utf-8-sig")) >= args.count - 3
            except (OSError, ValueError):
                return False

        def read():
            while not stop.is_set() and process.poll() is None:
                try:
                    for window in ax.application(process.pid).read("AXWindows") or []:
                        measure_cost.read_tree(window, limit=200)
                        reads[0] += 1
                        if finishing() and window.read("AXTitle") == DIALOG and measure_cost.find_role(window, "AXButton", title="OK"):
                            described[0] = True
                except Exception:  # A window can close while it is read, and the process can end.
                    pass
                time.sleep(args.read_every)
        try:
            wait_for_start(process, project, lambda: (resources / "mark.json").exists(), BUILD, timeout=120, awake=not args.dormant)
            if not args.dormant:
                time.sleep(2)
                threading.Thread(target=read, daemon=True).start()
            began = time.monotonic()
            (resources / "go.txt").write_text("go")
            end = time.monotonic() + args.timeout
            while process.poll() is None and time.monotonic() < end:
                time.sleep(0.5)
                if '"done"' in (resources / "mark.json").read_text(encoding="utf-8-sig"):
                    process.wait(timeout=60)  # Every dialog is done; 4D is quitting.
        except subprocess.TimeoutExpired:
            pass
        finally:
            stop.set()
            hung = process.poll() is None
            if hung:
                process.kill()
                process.wait(timeout=30)
    progress = resources / "progress.txt"
    done = int(progress.read_text(encoding="utf-8-sig")) if progress.exists() else 0
    mark = json.loads((resources / "mark.json").read_text(encoding="utf-8-sig"))["phase"]
    error = (resources / "error.json").read_text(encoding="utf-8-sig") if (resources / "error.json").exists() else None
    # With the bridge, the last dialogs must still be described: no window before them left anything
    # behind that keeps the bridge from attaching.
    needs = args.variant != "none" and not args.dormant
    passed = mark == "done" and process.returncode == 0 and done == args.count and not error and (described[0] or not needs)
    report = {"passed": passed, "windows": done, "of": args.count, "exit": process.returncode, "timedOut": hung, "error": error,
              "seconds": round(time.monotonic() - began, 1), "clientReads": reads[0], "lastDescribed": described[0],
              "runtime": [l for l in log.read_text(errors="replace").splitlines() if "weak reference" in l]}
    if not passed and not hung:
        report["crash"] = crash_report(process.pid, since)
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--server", required=True, type=Path)
    parser.add_argument("--kit", type=Path, help="A released kit's folder, with Plugins and Components")
    parser.add_argument("--variant", choices=("dropin", "none"), default="dropin")
    parser.add_argument("--intel", action="store_true", help="Run 4D under Rosetta")
    parser.add_argument("--dormant", action="store_true", help="No accessibility client")
    parser.add_argument("--count", type=int, default=200)
    parser.add_argument("--ticks", type=int, default=1, help="Ticks each dialog stays open")
    parser.add_argument("--read-every", type=float, default=0.05)
    parser.add_argument("--repeat", type=int, default=1)
    parser.add_argument("--timeout", type=int, default=600)
    parser.add_argument("--expect-abort", action="store_true", help="Succeed only if a run ends in the weak-reference abort")
    args = parser.parse_args()
    if subprocess.run(["pgrep", "-x", "4D"], capture_output=True).returncode == 0:
        parser.error("Close 4D first")
    label = args.variant if args.variant == "none" else args.kit.name if args.kit else "checkout"
    fixture, project = measure_cost.prepare(
        args.server.expanduser().resolve(), args.variant, 0, name=f"window-churn-{label}", startup=STARTUP, forms=forms(),
        extra_methods={"ChurnMain": MAIN, "ChurnMainForm": MAIN_FORM, "ChurnDialogs": DIALOGS, "ChurnShipForm": SHIP_FORM})
    if args.kit and args.variant != "none":
        for folder, name in (("Plugins", "AccessibilityBridge.bundle"), ("Components", "AccessibilityBridge.4dbase")):
            shutil.rmtree(fixture / folder / name)
            shutil.copytree(args.kit / folder / name, fixture / folder / name, symlinks=True)
    bundle = fixture / "Plugins/AccessibilityBridge.bundle/Contents"
    version = plistlib.loads((bundle / "Info.plist").read_bytes()).get("CFBundleShortVersionString") if bundle.exists() else None
    reports = []
    for attempt in range(args.repeat):
        report = {"build": label, "version": version, "native": sha(bundle / "MacOS/AccessibilityBridge")[:12] if version else None,
                  "intel": args.intel, "attempt": attempt + 1, **run(fixture, project, args)}
        print(json.dumps(report), flush=True)
        reports.append(report)
    # AppKit makes the same weak reference itself when a client reads a closing window's title bar
    # buttons, with or without the bridge. Only a report with no bridge code on the stack shows that.
    aborted = [r for r in reports if r["runtime"]]
    appkit = [r for r in aborted if r.get("crash") and not r["crash"]["bridge"]]
    ours = [r for r in aborted if r not in appkit]
    finished = [r for r in reports if r["passed"]]
    passed = bool(ours) if args.expect_abort else bool(finished) and len(finished) + len(appkit) == len(reports)
    print(f"{'PASS' if passed else 'FAIL'}: of {len(reports)} runs, {len(finished)} finished, {len(ours)} aborted on a dying window in the bridge "
          f"or without a report, {len(appkit)} in AppKit alone")
    sys.exit(0 if passed else 1)


if __name__ == "__main__":
    main()
