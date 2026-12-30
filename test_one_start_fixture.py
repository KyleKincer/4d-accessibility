#!/usr/bin/env python3
"""Check that a form with a lifecycle area starts one accessibility session, not two.

Once an accessibility client has read a window, two things can start the bridge in a form: its
lifecycle area, from the host project's methods, and the window watcher, from the component. Each
keeps its own process variables, so neither sees the other's registration. When both started one
form, the second session replaced the first, and AXB_Pulse ran twice.

The fixture opens compiled dialogs in real 4D while the bridge is active. Every other one takes
half a second to load, which lets the watcher ask first, and every fourth one is shown in the window
of the dialog before it. A process samples the names of the
bridge's per-session processes, and each dialog must have exactly one.

It then opens a form that has the area in a project without the host methods, where the area can
never start. The watcher must still describe that form.
"""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT / "tests"))
import mac_ax as ax  # noqa: E402
import measure_cost  # noqa: E402
from fixture_desktop import wait_for_start  # noqa: E402
from build_component import BUILD, PACKAGE, verify_package  # noqa: E402

TITLE = "One start"
STARTUP = """var $process : Integer
ON ERR CALL("CostError")
Use (Storage)
 Storage.one:=New shared object("dialog"; 0; "done"; False)
End use
$process:=New process("OneMain"; 0; "Main window")
$process:=New process("OneDialogs"; 0; "Dialogs")
$process:=New process("OneSample"; 0; "Sampler")
"""
MAIN = """var $window : Integer
ON ERR CALL("CostError")
$window:=Open form window("OneMain"; Plain form window; 40; 60)
DIALOG("OneMain"; New object)
CLOSE WINDOW($window)
While ((Process number("Dialogs")#0) | (Process number("Sampler")#0))
 DELAY PROCESS(Current process; 10)
End while
DELAY PROCESS(Current process; 60)
CostMark("done")
QUIT 4D
"""
MAIN_FORM = """Case of
 : (Form event code=On Load)
  SET TIMER(10)
  CostMark("started")
 : (Form event code=On Timer)
  If (Storage.one.done)
   CANCEL
  End if
End case
"""
DIALOGS = """var $window; $index : Integer
ON ERR CALL("CostError")
While (Not(File("/RESOURCES/go.txt").exists))
 DELAY PROCESS(Current process; 10)
End while
For ($index; 1; Num(File("/RESOURCES/count.txt").getText()))
 // Every fourth dialog follows the one before it in the same window.
 If ($index%4#0)
  $window:=Open form window("OneDialog"; Plain form window; 420; 120)
 End if
 Use (Storage.one)
  Storage.one.dialog:=$index
 End use
 DIALOG("OneDialog"; New object("title"; "One start "+String($index); "slow"; $index%2=0; "ticks"; 0; "limit"; Num(File("/RESOURCES/ticks.txt").getText())))
 If ($index%4#3)
  CLOSE WINDOW($window)
  DELAY PROCESS(Current process; 30)
 End if
End for
If ($index%4=0)
 CLOSE WINDOW($window)
End if
Use (Storage.one)
 Storage.one.done:=True
End use
"""
# A session replaced as it starts keeps its process for a few ticks: sample on each one.
SAMPLE = """var $seen; $process : Object
var $key : Text
ON ERR CALL("CostError")
$seen:=New object
While (Not(Storage.one.done))
 For each ($process; Get process activity(Processes only).processes)
  If ((Length($process.name)=40) && (Position("AXB "; $process.name)=1) && Not(OB Is defined($seen; $process.name)))
   $seen[$process.name]:=Storage.one.dialog
  End if
 End for each
 DELAY PROCESS(Current process; 1)
End while
File("/RESOURCES/sessions.json").setText(JSON Stringify($seen))
"""
DIALOG_FORM = """Case of
 : (Form event code=On Load)
  If (Form.slow)
   DELAY PROCESS(Current process; 30)
  End if
  SET WINDOW TITLE(Form.title)
  SET TIMER(1)
 : (Form event code=On Timer)
  Form.ticks:=Form.ticks+1
  If (Form.ticks>=Form.limit)
   ACCEPT
  End if
End case
"""
AREA = {"type": "plugin", "pluginAreaKind": "%AXB Area", "dataSource": "", "left": 0, "top": 0, "width": 1, "height": 1,
        "enterable": False, "focusable": False, "printable": False}


def forms(area):
    events = {"events": ["onLoad", "onTimer"]}
    main = {"windowTitle": "Main window", "width": 300, "height": 100, "method": "OneMainForm", **events, "pages": [None, {"objects": {
        "note": {"type": "input", "dataSource": "Form.note", "left": 10, "top": 20, "width": 200, "height": 20}}}]}
    dialog = {"windowTitle": TITLE, "width": 300, "height": 120, "method": "OneDialogForm", **events, "pages": [None, {"objects": {
        "name": {"type": "input", "dataSource": "Form.name", "left": 10, "top": 20, "width": 200, "height": 20},
        "ok": {"type": "button", "text": "OK", "action": "accept", "left": 200, "top": 80, "width": 80, "height": 26}}}]}
    if area:
        dialog["pages"][0] = {"objects": {"__AXB_Bridge": AREA}}
    return {"OneMain": main, "OneDialog": dialog}


def run(fixture, project, count, ticks, intel):
    resources = fixture / "Resources"
    (resources / "count.txt").write_text(str(count))
    (resources / "ticks.txt").write_text(str(ticks))
    command = [str(measure_cost.APPLICATION), "--project", str(project), "--dataless", "--opening-mode", "compiled", "--webadmin-auto-start", "false"]
    if intel:
        command = ["arch", "-x86_64", *command]
    described = set()
    with (BUILD / "one-start.log").open("w") as out:
        process = subprocess.Popen(command, stdout=out, stderr=out)
        try:
            wait_for_start(process, project, lambda: (resources / "mark.json").exists(), BUILD, timeout=120)
            measure_cost.wake_read(process.pid, timeout=60)
            (resources / "go.txt").write_text("go")
            end = time.monotonic() + 60 + count * (ticks / 60 + 2)
            while process.poll() is None and time.monotonic() < end:
                try:
                    for window in ax.application(process.pid).read("AXWindows") or []:
                        title = window.read("AXTitle") or ""
                        if title.startswith(TITLE + " ") and title[len(TITLE) + 1:].isdigit() and measure_cost.find_role(window, "AXButton", title="OK"):
                            described.add(int(title[len(TITLE) + 1:]))
                except Exception:  # A window can close while it is read, and the process can end.
                    pass
                time.sleep(0.05)
            code = process.poll()
        finally:
            if process.poll() is None:
                process.kill()
                process.wait()
    try:
        sessions = json.loads((resources / "sessions.json").read_text(encoding="utf-8-sig"))
    except (OSError, ValueError):
        sessions = None
    error = resources / "error.json"
    return {"exit": code, "described": sorted(described), "sessions": sessions, "error": error.read_text() if error.exists() else None}


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--server", required=True, type=Path)
    parser.add_argument("--intel", action="store_true", help="Run 4D under Rosetta")
    parser.add_argument("--count", type=int, default=20)
    args = parser.parse_args()
    if not ax.trusted():
        parser.error("Needs Accessibility permission")
    if subprocess.run(["pgrep", "-x", "4D"], capture_output=True).returncode == 0:
        parser.error("Close 4D first")
    verify_package(PACKAGE)
    server, failures = args.server.expanduser().resolve(), []
    methods = {"OneMain": MAIN, "OneMainForm": MAIN_FORM, "OneDialogs": DIALOGS, "OneDialogForm": DIALOG_FORM, "OneSample": SAMPLE}

    def check(condition, message):
        print(f"{'PASS' if condition else 'FAIL'}: {message}", flush=True)
        if not condition:
            failures.append(message)

    fixture, project = measure_cost.prepare(server, "area", 0, name="one-start", startup=STARTUP, extra_methods=methods, forms=forms(False))
    report = run(fixture, project, args.count, 90, args.intel)
    check(report["exit"] == 0 and not report["error"], f"4D quits normally (exit {report['exit']}, error {report['error']})")
    starts = {n: 0 for n in range(1, args.count + 1)}
    for dialog in (report["sessions"] or {}).values():
        if dialog:
            starts[dialog] += 1
    quick, slow = [starts[n] for n in starts if n % 2], [starts[n] for n in starts if n % 2 == 0]
    check(set(quick) == {1}, f"each dialog has one session: {quick}")
    check(set(slow) == {1}, f"each dialog that loads slowly has one session: {slow}")
    missing = sorted(set(starts) - set(report["described"]))
    check(not missing, f"every dialog is described: {args.count - len(missing)} of {args.count}, missing {missing}")

    fixture, project = measure_cost.prepare(server, "dropin", 0, name="one-start", startup=STARTUP, extra_methods=methods, forms=forms(True))
    report = run(fixture, project, 4, 300, args.intel)
    check(report["exit"] == 0 and not report["error"], f"without host methods, 4D quits normally (exit {report['exit']}, error {report['error']})")
    check(report["described"] == [1, 2, 3, 4], f"without host methods, the watcher describes a form whose area never starts: {report['described']} of 4")
    print("PASS: one session for each form" if not failures else "FAIL: " + "; ".join(failures))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
