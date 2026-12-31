#!/usr/bin/env python3
"""Check that large unconfigured list boxes stay complete grids, installed drop-in, compiled.

The form has two list boxes no application code describes: a collection of 2,000 rows whose
selection 4D keeps in Form.picked, and an array list box of 1,500 rows with its own selection
array. Through external AX, as an assistive client, the test checks each exposes every row as
a table row, reads an off-screen cell, selects rows from AX and by pressing a cell of a column
that is not enterable, opens a cell of one that is, reveals an
off-screen row, follows a sort in place, and follows rows hidden through the row control array.
It times each step: an action that worked but took seconds is a failure too.

    python3 test_large_auto_grids.py --server "/Applications/4D/4D Server.app" [--variant area]
"""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import time

from build_component import PACKAGE, ROOT, verify_package
import measure_cost

sys.path.insert(0, str(ROOT / "tests"))
import mac_ax as ax
from fixture_desktop import activate_fixture, wait_for_start

COLLECTION_ROWS, ARRAY_ROWS = 2000, 1500
LIMIT_SECONDS = 2
FAILURE = -25200  # kAXErrorFailure

STARTUP = """var $data : Object
var $window; $i : Integer
ON ERR CALL("CostError")
$data:=New object("rows"; New collection; "picked"; New collection)
For ($i; 1; """ + str(COLLECTION_ROWS) + """)
 $data.rows.push(New object("name"; "Row "+String($i); "amount"; $i*3))
End for
$window:=Open form window("Grids"; Plain form window)
DIALOG("Grids"; $data)
CLOSE WINDOW($window)
QUIT 4D
"""

FORM_METHOD = """var $i : Integer
Case of
 : (Form event code=On Load)
  ARRAY TEXT(Items; """ + str(ARRAY_ROWS) + """)
  ARRAY LONGINT(Counts; """ + str(ARRAY_ROWS) + """)
  ARRAY BOOLEAN(ItemsSelection; """ + str(ARRAY_ROWS) + """)
  ARRAY LONGINT(ItemsControl; """ + str(ARRAY_ROWS) + """)
  For ($i; 1; """ + str(ARRAY_ROWS) + """)
   Items{$i}:="Item "+String($i)
   Counts{$i}:=$i
  End for
  CostMark("ready")
  SET TIMER(6)
 : (Form event code=On Timer)
  CostMark("ready")
  File("/RESOURCES/state.json").setText(JSON Stringify(New object("picked"; Form.picked.extract("name"); "itemsSelected"; Find in array(ItemsSelection; True); "first"; Form.rows[0].name)))
End case
"""

# In place: the same collection, its objects moved under the same positional keys.
SORT = 'Form.rows.sort(Formula($1.value.amount>$1.value2.amount))\nForm.rows:=Form.rows\n'
HIDE = 'var $i : Integer\nFor ($i; 1; 10)\n ItemsControl{$i}:=lk row is hidden\nEnd for\nLISTBOX SET ARRAY(*; "ItemsList"; lk control array; ->ItemsControl)\n'


DECLARATIONS = "ARRAY TEXT(Items; 0)\nARRAY LONGINT(Counts; 0)\nARRAY BOOLEAN(ItemsSelection; 0)\nARRAY LONGINT(ItemsControl; 0)\n"


def grids_form():
    objects = {
        "Rows": {"type": "listbox", "listboxType": "collection", "dataSource": "Form.rows", "selectedItemsSource": "Form.picked",
                 "selectionMode": "multiple", "left": 10, "top": 10, "width": 420, "height": 300, "scrollbarVertical": "visible",
                 "columns": [{"name": c, "dataSource": "This." + c, "width": 190, "header": {"name": c + "Header", "text": c.title()}}
                             for c in ("name", "amount")]},
        "ItemsList": {"type": "listbox", "listboxType": "array", "dataSource": "ItemsSelection", "selectionMode": "single",
                  "left": 450, "top": 10, "width": 420, "height": 300, "scrollbarVertical": "visible",
                  "columns": [{"name": "ItemColumn", "dataSource": "Items", "width": 200, "enterable": False, "header": {"name": "ItemsHeader", "text": "Item"}},
                              {"name": "CountColumn", "dataSource": "Counts", "width": 190, "header": {"name": "CountsHeader", "text": "Count"}}]},
        "Sort": {"type": "button", "text": "Sort", "method": "GridSort", "events": ["onClick"], "left": 10, "top": 330, "width": 100, "height": 28},
        "Hide": {"type": "button", "text": "Hide", "method": "GridHide", "events": ["onClick"], "left": 120, "top": 330, "width": 100, "height": 28},
        "Close": {"type": "button", "text": "Close", "action": "cancel", "left": 770, "top": 330, "width": 100, "height": 28},
    }
    return {"windowTitle": "AXB grids", "width": 885, "height": 370, "method": "GridsForm",
            "events": ["onLoad", "onTimer"], "pages": [None, {"objects": objects}]}


def prepare(server, variant):
    return measure_cost.prepare(server, variant, 1000, name="grids", startup=STARTUP, forms={"Grids": grids_form()},
                                extra_methods={"GridsForm": FORM_METHOD, "GridSort": SORT, "GridHide": HIDE, "Compiler_Grids": DECLARATIONS})


def timed(action, done, timeout=LIMIT_SECONDS * 4):
    """Run an AX action and wait until 4D shows its effect; return (result, seconds)."""
    began = time.monotonic()
    result = action()
    while time.monotonic() - began < timeout:
        value = done()
        if value:
            return result, round(time.monotonic() - began, 3)
        time.sleep(0.02)
    return result, None


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--server", required=True, type=Path)
    parser.add_argument("--variant", choices=("dropin", "area"), default="dropin")
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    if not ax.trusted():
        parser.error("Needs Accessibility permission")
    if subprocess.run(["pgrep", "-x", "4D"], capture_output=True).returncode == 0:
        parser.error("Close 4D first")
    verify_package(PACKAGE)
    fixture, project = prepare(args.server.expanduser().resolve(), args.variant)
    resources = fixture / "Resources"
    for name in ("mark.json", "state.json", "error.json"):
        (resources / name).unlink(missing_ok=True)
    command = [str(measure_cost.APPLICATION), "--project", str(project), "--dataless", "--opening-mode", "compiled", "--webadmin-auto-start", "false"]
    log = (measure_cost.BUILD / f"grids-{args.variant}.log").open("w")
    process = subprocess.Popen(command, stdout=log, stderr=log)
    results, failures = {"variant": args.variant, "steps": {}}, []

    def check(condition, message, seconds=None, limit=LIMIT_SECONDS):
        results["steps"][message] = {"passed": bool(condition), "seconds": seconds}
        if not condition:
            failures.append(message)
        elif seconds is not None and seconds > limit:
            failures.append(f"{message}: took {seconds} s")
        print(("PASS" if condition else "FAIL") + f": {message}" + (f" ({seconds} s)" if seconds is not None else ""), flush=True)

    def state():
        try:
            return json.loads((resources / "state.json").read_text(encoding="utf-8-sig"))
        except (OSError, ValueError):
            return {}

    try:
        wait_for_start(process, project, lambda: (resources / "mark.json").exists(), measure_cost.BUILD, timeout=120)
        woke = measure_cost.wake_read(process.pid, timeout=120)
        results["wake"] = woke
        check(woke.get("wakeSeconds", 999) <= 20, "the woken window, about 11,000 elements, can be read whole within 20 s", woke.get("wakeSeconds"), limit=20)
        app = ax.application(process.pid)
        window = app.read("AXWindows")[0]
        tables, pending = [], [window]
        while pending:
            element = pending.pop()
            if element.read("AXRole") == "AXTable":
                tables.append(element)
            else:
                pending.extend(measure_cost.children(element))
        by_rows = {t.count("AXRows"): t for t in tables}
        check(set(by_rows) == {COLLECTION_ROWS, ARRAY_ROWS}, f"both unconfigured list boxes are grids with every row: {sorted(by_rows)}")
        rows, items = by_rows.get(COLLECTION_ROWS), by_rows.get(ARRAY_ROWS)
        if rows is None or items is None:
            raise AssertionError("Missing grids")

        def text(table, column, row):
            try:
                cell = table.cell(column, row)
            except RuntimeError:
                return None  # a grid being replaced, as while 4D publishes a new order
            content = (cell.read("AXChildren") or [cell])[0]
            return content.read("AXValue")

        _, seconds = timed(lambda: None, lambda: text(rows, 0, 1799) == "Row 1800")
        check(seconds is not None, "an off-screen collection cell reads its value", seconds)
        _, seconds = timed(lambda: None, lambda: text(items, 1, 1399) == "1400")
        check(seconds is not None, "an off-screen array cell reads its value", seconds)

        row = rows.slice("AXRows", 1199, 1)[0]
        _, seconds = timed(lambda: rows.set_elements("AXSelectedRows", [row]), lambda: state().get("picked") == ["Row 1200"])
        check(seconds is not None, "AXSelectedRows selects row 1,200 in 4D (Form.picked)", seconds)
        _, seconds = timed(lambda: None, lambda: [r.read("AXIndex") for r in rows.read("AXSelectedRows") or []] == [1199])
        check(seconds is not None, "the grid reports row 1,200 selected", seconds)

        cell = items.cell(0, 999)
        _, seconds = timed(lambda: cell.press(), lambda: state().get("itemsSelected") == 1000)
        check(seconds is not None, "AXPress on an array cell selects its row in 4D", seconds)
        _, seconds = timed(lambda: None, lambda: [r.read("AXIndex") for r in items.read("AXSelectedRows") or []] == [999])
        check(seconds is not None, "the array grid reports the pressed row selected", seconds)

        # Revealing and pressing act only while 4D is the active application, as for a person.
        activate_fixture(process, project, "AXB grids")
        # A reveal is refused while another action is under way, and the client is not told: wait for the
        # receipt of the press above. Actions are also refused while 4D is not yet the key application:
        # wait until the cell offers one.
        def settled():
            pending = [window]
            while pending:
                element = pending.pop()
                if element.read("AXHelp") in ("Action queued", "Waiting for the application to complete the action"):
                    return False
                if element.read("AXRole") != "AXTable":
                    pending.extend(measure_cost.children(element))
            return True

        _, seconds = timed(lambda: None, settled)
        check(seconds is not None, "the press on the array cell is confirmed", seconds)
        far = rows.cell(0, 1949)
        far_content = (far.read("AXChildren") or [far])[0]
        timed(lambda: None, lambda: "AXPress" in far_content.actions(), timeout=5)
        _, seconds = timed(lambda: far_content.perform("AXScrollToVisible"),
                           lambda: any(r.read("AXIndex") == 1949 for r in rows.read("AXVisibleRows") or []))
        check(seconds is not None, "AXScrollToVisible scrolls row 1,950 into view", seconds)

        activate_fixture(process, project, "AXB grids")
        button = measure_cost.find_role(window, "AXButton", title="Sort")
        _, seconds = timed(lambda: button.press(), lambda: text(rows, 0, 0) == "Row 2000")
        check(seconds is not None, "a sort in place under the same positional keys shows the new first row", seconds)

        button = measure_cost.find_role(window, "AXButton", title="Hide")
        _, seconds = timed(lambda: button.press(), lambda: items.count("AXRows") == ARRAY_ROWS - 10 and text(items, 0, 0) == "Item 11")
        check(seconds is not None, "rows hidden through the control array leave the grid", seconds)

        # The Count column is enterable, as columns are by default: a press opens the cell's editor
        # instead of selecting its row. Pressed as soon as the client has the cell, its value may not be
        # loaded: the client then gets an error, never success for a press that did nothing.
        activate_fixture(process, project, "AXB grids")
        cell, codes = items.cell(1, 700), []

        def press():
            codes.append(cell.press())
            return codes[-1] == 0

        _, seconds = timed(lambda: None, press)
        check(seconds is not None and set(codes[:-1]) <= {FAILURE}, "AXPress on an enterable cell returns an error until its value is loaded, then success", seconds)
        print(f"  codes: {codes}", flush=True)
        results["pressCodes"] = codes
        check(codes[0] == FAILURE, "the first press came before the value and was refused with kAXErrorFailure")
        _, seconds = timed(lambda: None, lambda: cell.read("AXFocused") is True)
        check(seconds is not None, "the press that returned success opened the cell's editor", seconds)

        samples = []
        for _ in range(30):
            began = time.perf_counter()
            items.read("AXRole"); rows.count("AXRows"); text(rows, 1, 5)
            samples.append((time.perf_counter() - began) * 1000 / 3)
        samples.sort()
        results["attributeReadMs"] = round(samples[len(samples) // 2], 2)
        check(results["attributeReadMs"] < 10, f"grid attribute reads take {results['attributeReadMs']} ms each")
    finally:
        if process.poll() is None:
            process.terminate()
            try:
                process.wait(timeout=30)
            except subprocess.TimeoutExpired:
                process.kill()
        log.close()
    results["passed"] = not failures
    if args.output:
        args.output.write_text(json.dumps(results, indent=1) + "\n")
    if failures:
        print("FAIL: " + "; ".join(failures))
        return 1
    print("PASS: large unconfigured list boxes are complete, fast grids")
    return 0


if __name__ == "__main__":
    sys.exit(main())
