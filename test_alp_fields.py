#!/usr/bin/env python3
"""Check that reading an AreaList Pro list of database fields is safe for the application.

A form with no bridge code shows fields of a table, one of them with the password format, beside a
calculated column. The same steps run twice, each in its own 4D: once with nobody reading, once with
a client that reads the whole window over and over. The steps leave no record loaded, open and modify
a record, sort, scroll, change the selection with and without telling AreaList, and open a cell.
After each step the two runs must agree on the current record, its unsaved changes, the selection
and its order, the locked records, and every form event, object event, AreaList event and
calculated-column callback the application's own code received. In the run with a reader, the
published rows must be the records AreaList shows, and the password text must appear nowhere.

    python3 test_alp_fields.py --server "/Applications/4D/4D Server.app" --run [--records 300 3000]
"""
import argparse
import json
from pathlib import Path
import subprocess
import threading
import time
import uuid

from build_component import BUILD, find_alp_plugin
import test_alp_password as base
from test_alp_password import ax, wait_for_start, wake

SECRET, COLUMNS = 4, 5
OLD = 1  # Seconds a client may still get what the list showed before a change.
EVENTS = ["onLoad", "onUnload", "onTimer", "onPluginArea", "onClick", "onDoubleClick", "onDataChange", "onGettingFocus", "onLosingFocus",
          "onBeforeKeystroke", "onAfterKeystroke", "onAfterEdit", "onBeforeDataEntry", "onAfterSort", "onSelectionChange", "onOutsideCall",
          "onActivate", "onDeactivate", "onValidate", "onScroll", "onBoundVariableChange", "onHeader", "onDetail", "onDisplayDetail"]
STARTUP = """var $i; $window : Integer
ON ERR CALL("PwError")
counts:=New object
calls:=New collection
TRUNCATE TABLE([Card])
For ($i; 1; //COUNT)
 CREATE RECORD([Card])
 [Card]number:=$i
 [Card]name:="Card "+String($i; "00000")
 [Card]paid:=($i%2=0)
 [Card]code:="marzipan"+String($i)
 [Card]rank:=(($i*7919)%100003)
 SAVE RECORD([Card])
End for
UNLOAD RECORD([Card])
READ ONLY([Card])
ALL RECORDS([Card])
ORDER BY([Card]; [Card]number)
$window:=Open form window("Hidden"; Plain form window)
DIALOG("Hidden"; New object("note"; "Ordinary note"))
QUIT 4D
"""
FORM = """var $error; $i : Integer
var $area : Pointer
var $file : 4D.File
var $command : Object
var $formula : Text
Tally("form "+String(Form event code)+" "+String(FORM Event.objectName))
Case of
 : (Form event code=On Load)
  $area:=OBJECT Get pointer(Object named; "Lines")
  Form.area:=$area->
  $error:=AL_AddColumn(Form.area; ->[Card]number)
  $error:=AL_AddColumn(Form.area; ->[Card]name)
  $error:=AL_AddColumn(Form.area; ->[Card]paid)
  $error:=AL_AddColumn(Form.area; ->[Card]code)
  $error:=AL_AddCalculatedColumn(Form.area; Is text; "Calculate")
  For ($i; 1; 5)
   AL_SetColumnTextProperty(Form.area; $i; ALP_Column_HeaderText; Choose($i; ""; "Number"; "Name"; "Paid"; "Code"; "Calculated"))
   AL_SetColumnRealProperty(Form.area; $i; ALP_Column_Width; 110)
   AL_SetColumnLongProperty(Form.area; $i; ALP_Column_Enterable; Num(($i=2) | ($i=4)))
  End for
  AL_SetColumnLongProperty(Form.area; 3; ALP_Column_DisplayControl; 0)
  AL_SetColumnTextProperty(Form.area; 4; ALP_Column_Format; Char(8226))
  AL_SetAreaLongProperty(Form.area; ALP_Area_EntryClick; 2)
  AL_SetAreaTextProperty(Form.area; ALP_Area_CallbackMethOnEvent; "Happened")
  AL_SetAreaTextProperty(Form.area; ALP_Area_CallbackMethEntryStart; "EntryStart")
  AL_SetAreaTextProperty(Form.area; ALP_Area_CallbackMethSelect; "AreaSelect")
  SET TIMER(6)
 : (Form event code=On Timer)
  $file:=File("/RESOURCES/command.json")
  If ($file.exists)
   $command:=JSON Parse($file.getText())
   $file.delete()
   Form.reply:=New object("id"; $command.id)
   For each ($formula; $command.do)
    Form.doing:=$formula
    EXECUTE FORMULA($formula)
   End for each
   If ($command.shown=True)
    Form.reply.shown:=Shown(Form.area)
   End if
   Form.reply.facts:=Facts
   File("/RESOURCES/reply.tmp").setText(JSON Stringify(Form.reply))
   $file:=File("/RESOURCES/reply.tmp").moveTo(Folder("/RESOURCES"); "reply.json")
  End if
  If (Not(File("/RESOURCES/state.json").exists))
   File("/RESOURCES/state.json").setText(JSON Stringify(New object("compiled"; Is compiled mode)))
  End if
End case
"""
METHODS = {
    "Tally": '#DECLARE($name : Text)\ncounts[$name]:=Num(counts[$name])+1\n',
    # The rows the callback is asked for, so that one more call or one more row shows.
    "Calculate": """#DECLARE($area : Integer; $column : Integer; $kind : Integer; $values : Pointer; $first : Integer; $count : Integer)
var $i : Integer
ARRAY LONGINT($numbers; 0)
Tally("calculated")
calls.push(New collection($first; $count))
SELECTION RANGE TO ARRAY($first; $first+$count-1; [Card]number; $numbers)
For ($i; 1; Size of array($numbers))
 $values->{$i}:="Twice "+String($numbers{$i}*2)
End for
""",
    "Happened": '#DECLARE($area : Integer; $event : Integer; $c : Integer; $r : Integer; $m : Integer) -> $go : Integer\nTally("event "+String($event))\n$go:=1\n',
    "EntryStart": '#DECLARE($area : Integer; $cause : Integer)\nTally("entry start")\n',
    "AreaSelect": '#DECLARE($area : Integer)\nTally("area selected")\n',
    # Whether another process can have each record: nothing but this form may hold one.
    "Rival": """#DECLARE($file : Text)
var $held : Collection
$held:=New collection
READ WRITE([Card])
ALL RECORDS([Card])
While (Not(End selection([Card])))
 LOAD RECORD([Card])
 If (Locked([Card]))
  $held.push([Card]number)
 End if
 NEXT RECORD([Card])
End while
UNLOAD RECORD([Card])
File("/RESOURCES/"+$file).setText(JSON Stringify($held))
""",
    "Facts": """#DECLARE() -> $facts : Object
var $digest : Text
var $order : Collection
$order:=New collection
ARRAY LONGINT($records; 0)
LONGINT ARRAY FROM SELECTION([Card]; $records)
ARRAY TO COLLECTION($order; $records)
$digest:=Generate digest(JSON Stringify($order); SHA256 digest)
$facts:=New object("selection"; Records in selection([Card]); "order"; $digest; "selected"; Selected record number([Card]); "record"; Record number([Card]); \\
 "loaded"; Is record loaded([Card]); "modified"; Modified record([Card]); "locked"; Locked([Card]); "readOnly"; Read only state([Card]); \\
 "number"; [Card]number; "name"; [Card]name; "counts"; OB Copy(counts); "calls"; calls.copy(); \\
 "rows"; AL_GetAreaLongProperty(Form.area; ALP_Area_Rows); "sort"; AL_GetAreaTextProperty(Form.area; ALP_Area_SortList); "top"; AL_GetAreaLongProperty(Form.area; ALP_Area_TopRow); \\
 "entry"; AL_GetAreaLongProperty(Form.area; ALP_Area_EntryInProgress); "row"; AL_GetAreaLongProperty(Form.area; ALP_Area_SelRow); "focus"; OBJECT Get name(Object with focus))
""",
    # What AreaList itself holds for the rows on screen.
    "Shown": """#DECLARE($area : Integer) -> $rows : Collection
var $row; $column; $error : Integer
var $text : Text
var $values : Collection
$rows:=New collection
For ($row; AL_GetAreaLongProperty($area; ALP_Area_TopRow); AL_GetAreaLongProperty($area; ALP_Area_Rows))
 If ((AL_GetRowRealProperty($area; $row; ALP_Row_RowOffset)-AL_GetAreaRealProperty($area; ALP_Area_ScrollTop))>=AL_GetAreaRealProperty($area; ALP_Area_ListHeight))
  break
 End if
 $values:=New collection
 For ($column; 1; 5)
  $text:=""
  $error:=AL_GetCellPtrProperty($area; $row; $column; ALP_Cell_FormattedValue; ->$text)
  If ($error#0)
   $text:=""  // Not fetched yet, just after a change.
  End if
  $values.push($text)
 End for
 $rows.push(New object("row"; $row; "values"; $values))
End for
""",
    "Compiler_Fields": "C_TEXT(Tally; $1)\nC_TEXT(Rival; $1)\nC_OBJECT(Facts; $0)\nC_LONGINT(Shown; $1)\nC_COLLECTION(Shown; $0)\nC_OBJECT(counts)\nC_COLLECTION(calls)\nC_LONGINT(Calculate; $1; $2; $3; $5; $6)\nC_POINTER(Calculate; $4)\n"
                       "C_LONGINT(Happened; $0; $1; $2; $3; $4; $5)\nC_LONGINT(EntryStart; $1; $2)\nC_LONGINT(AreaSelect; $1)\n",
}
OBJECTS = {"Note": {"type": "input", "dataSource": "Form.note", "left": 10, "top": 10, "width": 200, "height": 22, "events": ["onGettingFocus", "onLosingFocus", "onDataChange"]},
           "Lines": {"type": "plugin", "pluginAreaKind": "%AreaListPro", "dataSource": "", "dataSourceTypeHint": "integer",
                     "left": 10, "top": 45, "width": 610, "height": 300, "events": ["onPluginArea"]}}
UPDATE = "AL_SetAreaLongProperty(Form.area; ALP_Area_UpdateData; 0)"
CLOSE = "AL_SetAreaLongProperty(Form.area; ALP_Area_EntryExit; 1)"
# What the application does. UPDATE tells AreaList that the selection or its records changed.
STEPS = [
    ("no record is loaded", ["UNLOAD RECORD([Card])"]),
    ("a record is open and modified", ["READ WRITE([Card])", "GOTO SELECTED RECORD([Card]; 5)", "LOAD RECORD([Card])", '[Card]name:="Unsaved change"']),
    ("scrolled with it open", ["AL_SetRowLongProperty(Form.area; 101; ALP_Row_ScrollTo; 0)"]),
    ("redrawn with it open", [UPDATE]),
    ("sorted by a click's route with it open", ['AL_SetAreaTextProperty(Form.area; ALP_Area_SortList; "-2")']),
    ("sorted back", ['AL_SetAreaTextProperty(Form.area; ALP_Area_SortList; "1")']),
    ("the record is let go", ["UNLOAD RECORD([Card])", "READ ONLY([Card])"]),
    ("scrolled to the end", ["AL_SetRowLongProperty(Form.area; AL_GetAreaLongProperty(Form.area; ALP_Area_Rows); ALP_Row_Reveal; 0; 1)"]),
    ("scrolled to the start", ["AL_SetAreaRealProperty(Form.area; ALP_Area_ScrollTop; 0)"]),
    ("the selection is in another order", ["ORDER BY([Card]; [Card]rank)", UPDATE]),
    ("other records of the same number", ["QUERY([Card]; [Card]number>100; *)", "QUERY([Card];  & ; [Card]number<=200)", "ORDER BY([Card]; [Card]number)", UPDATE]),
    ("again others of that number", ["QUERY([Card]; [Card]number>150; *)", "QUERY([Card];  & ; [Card]number<=250)", "ORDER BY([Card]; [Card]number; <)", UPDATE]),
    ("AreaList is not told of a new order", ["ORDER BY([Card]; [Card]number; >)"]),
    ("then it is", [UPDATE]),
    ("a record of the list is changed elsewhere", ["READ WRITE([Card])", "GOTO SELECTED RECORD([Card]; 3)", '[Card]name:="Renamed"', "SAVE RECORD([Card])", "UNLOAD RECORD([Card])", "READ ONLY([Card])", UPDATE]),
    ("no record at all", ["REDUCE SELECTION([Card]; 0)", UPDATE]),
    ("every record again", ["ALL RECORDS([Card])", "ORDER BY([Card]; [Card]number)", UPDATE]),
    ("a row selected", ["AL_SetAreaLongProperty(Form.area; ALP_Area_SelRow; 4)"]),
    ("the list has the focus", ["READ WRITE([Card])", 'GOTO OBJECT(*; "Lines")']),
    ("a name open for typing", ['AL_SetAreaTextProperty(Form.area; ALP_Area_EntryGotoCell; "3,2")']),
    ("its text changed", ['AL_SetAreaTextProperty(Form.area; ALP_Area_EntryText; "Typed name")']),
    ("a password open for typing", [CLOSE, 'AL_SetAreaTextProperty(Form.area; ALP_Area_EntryGotoCell; "6,4")']),
    ("the password changed", ['AL_SetAreaTextProperty(Form.area; ALP_Area_EntryText; "marzipan again")']),
    ("the list left", [CLOSE, 'GOTO OBJECT(*; "Note")', "UNLOAD RECORD([Card])", "READ ONLY([Card])"]),
]


def catalog():
    table, fields = uuid.uuid4().hex.upper(), [("number", 4), ("name", 10), ("paid", 1), ("code", 10), ("rank", 4)]
    ids = {name: uuid.uuid4().hex.upper() for name, _ in fields}
    body = "".join(f'<field name="{name}" uuid="{ids[name]}" type="{kind}" id="{i}"' + (' limiting_length="80"' if kind == 10 else "")
                   + (' unique="true"' if name == "number" else "") + ' never_null="true"/>' for i, (name, kind) in enumerate(fields, 1))
    return ('<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE base SYSTEM "http://www.4d.com/dtd/2007/base.dtd">\n'
            f'<base name="HiddenText" uuid="{uuid.uuid4().hex.upper()}" collation_locale="en"><schema name="DEFAULT_SCHEMA"/>'
            f'<table name="Card" uuid="{table}" id="1">{body}<primary_key field_name="number" field_uuid="{ids["number"]}"/></table></base>\n')


class Reader:
    """A client that reads every element of the window, again and again, on its own thread."""
    def __init__(self, window):
        self.window, self.stopped, self.passes, self.leaks, self.error = window, False, 0, [], None
        self.thread = threading.Thread(target=self.run, daemon=True)
        self.thread.start()

    def run(self):
        while not self.stopped:
            try:
                facts = tree(self.window)
            except Exception as error:  # An element can go while it is read; the next pass reads again.
                self.error = repr(error)
                continue
            self.leaks += [found for item in facts if (found := leaks(item))]
            self.passes += 1

    def stop(self):
        self.stopped = True
        self.thread.join(60)


def tree(window):
    """Every element of the window. Of a list longer than one AX array may be here, the rows on screen
    and every hundredth row."""
    pending, facts = [window], []
    while pending:
        element = pending.pop()
        facts.append(base.attributes(element))
        if element.read("AXRole") == "AXTable" and (count := element.count("AXRows") or 0) > 300:
            pending += element.read("AXVisibleRows") or []
            pending += element.read("AXColumns") or []
            pending += [element.cell(column, row) for row in range(0, count, 100) for column in range(COLUMNS)]
        else:
            pending += [e for e in element.read("AXChildren") or [] if isinstance(e, ax.Element)]
    return facts


def leaks(facts):
    found = {name: value for name, value in facts.items() if isinstance(value, str) and (base.WORD in value.lower() or "•" in value)}
    if f"/column.{SECRET}" in facts.get("AXIdentifier", "") and "/cell/" in facts["AXIdentifier"]:
        if facts.get("AXValue") not in (None, "", "Loading"):
            found["AXValue"] = facts["AXValue"]
        if facts.get("AXNumberOfCharacters") and facts.get("AXValue") != "Loading":
            found["AXNumberOfCharacters"] = facts["AXNumberOfCharacters"]
    return found


def play(project, compiled, arch, read, results):
    """Run the steps; return the application's account after each."""
    resources = base.FIXTURE / "Resources"
    for path in [*resources.glob("*.json"), *resources.glob("*.tmp")]:
        path.unlink()
    serial, account = [0], []

    def check(condition, message, detail=None):
        results.append({"passed": bool(condition), "name": message, **({} if condition else {"detail": detail})})
        print(f"{'PASS' if condition else 'FAIL'}: {results.label}: {message}" + ("" if condition else f" {str(detail)[:1500]}"), flush=True)

    def load(name):
        try:
            return json.loads((resources / name).read_text(encoding="utf-8-sig"))
        except (OSError, ValueError):
            return {}

    def do(*formulas, shown=False):
        serial[0] += 1
        (resources / "reply.json").unlink(missing_ok=True)
        (resources / "command.tmp").write_text(json.dumps({"id": serial[0], "do": formulas, "shown": shown}))
        (resources / "command.tmp").rename(resources / "command.json")
        ax.wait_for(lambda: load("reply.json").get("id") == serial[0], f"No reply: {formulas} {load('error.json')}", timeout=60)
        return load("reply.json")

    data = base.FIXTURE / "synthetic.4dd"
    process = base.launch(project, compiled, arch, ("--data", str(data), *([] if data.exists() else ["--create-data"])))
    reader = listener = None
    try:
        app = ax.application(process.pid)
        ax.wait_for(lambda: app.read("AXWindows"), "4D opened no window", timeout=120)
        time.sleep(1)
        app.set_boolean("AXFrontmost", True)
        time.sleep(1)
        wait_for_start(process, project, lambda: load("state.json"), BUILD, timeout=120, awake=False, area_list_demo=True, area_list_title=base.demo_title())
        check(ax.wait_for(lambda: load("state.json"), "No state", timeout=10)["compiled"] is compiled, f"4D runs in the intended mode, {'read' if read else 'not read'}")
        time.sleep(2)
        do("counts:=New object", "calls:=New collection")
        if read:
            window = next(w for w in app.read("AXWindows") if w.read("AXTitle") == base.TITLE)
            wake(process)
            table = ax.wait_for(lambda: (t := window.find("/Lines")) and t.count("AXRows") and t, "The list has no rows", timeout=30)
            listener, reader = base.Listener(process.pid), Reader(window)
        time.sleep(4)
        for name, formulas in [("nothing has happened", [])] + STEPS:
            do(*formulas)
            if read and formulas:
                early = moved(window, do) if "record" in name or "order" in name or "others" in name or "sorted" in name or "scrolled" in name else None
            time.sleep(4)
            done = reader.passes if read else 0
            state = do(shown=True)
            facts = state["facts"]
            if read:
                wrong = differences(window, state)
                check(not wrong, f"{name}: the rows on screen are AreaList's", wrong[:4])
                if formulas and early is not None:
                    results.lags[name] = early[0]
                    check(early[0] <= OLD, f"{name}: values from before the change were gone within {OLD} s (last seen at {early[0]} s)", early[1][:4])
                if "open for typing" in name or "changed" in name and facts["entry"]:
                    focused = app.read("AXFocusedUIElement")
                    got = base.attributes(focused) if focused else {}
                    if "password" in name:
                        check(got.get("AXSubrole") == "AXSecureTextField" and not got.get("AXValue") and f"/cell/6/column.{SECRET}" in got.get("AXIdentifier", ""), f"{name}: it is a secure field with no text", got)
                    else:
                        check(got.get("AXRole") == "AXTextField" and "/cell/3/column.2" in got.get("AXIdentifier", "") and got.get("AXValue") == ("Typed name" if "changed" in name else "Card 00003"), f"{name}: the editor has its own text", got)
            if name in ("a record is open and modified", "the record is let go", "the list left"):
                file = f"held-{serial[0]}.json"
                do(f'Form.process:=New process("Rival"; 0; "Rival"; "{file}")')
                ax.wait_for(lambda: (resources / file).exists(), "The other process did not finish", timeout=60)
                time.sleep(0.5)
                facts["held"] = json.loads((resources / file).read_text(encoding="utf-8-sig"))
            account.append((name, facts))
        if read:
            reader.stop()
            check(reader.passes >= len(STEPS), f"the window was read throughout ({reader.passes} times)", reader.error)
            noticed = [found for _, item in list(listener.values) if (found := leaks(item))]
            check(not reader.leaks and not noticed, "no password text, length or mark in any element or notification", (reader.leaks + noticed)[:4])
        check(not (resources / "error.json").exists(), f"the fixture reports no error, {'read' if read else 'not read'}", load("error.json"))
        extra = [t for w in app.read("AXWindows") or [] if (t := w.read("AXTitle")) not in (base.TITLE, "Application", None, "")]
        check(not extra, f"4D opened no other window, {'read' if read else 'not read'}", extra)
    except (AssertionError, RuntimeError, StopIteration) as error:
        check(False, f"the run finished, {'read' if read else 'not read'}", f"{error} {load('error.json')} {[w.read('AXTitle') for w in ax.application(process.pid).read('AXWindows') or []]}")
    finally:
        for item in (reader, listener):
            if item:
                item.stop()
        if process.poll() is None:
            process.terminate()
            process.wait(timeout=30)
    return account


def cells(window, rows):
    """What a client is given for these rows now: None where the cell has nothing to say yet."""
    table, given = window.find("/Lines"), {}
    for row in rows:
        if not table or row > (table.count("AXRows") or 0):
            continue
        values = []
        for column in range(COLUMNS):
            cell = table.cell(column, row - 1)
            if cell.read("AXHelp") in ("Loading cell value", "Not read: this row is not on screen"):
                values.append(None)
                continue
            content = (cell.read("AXChildren") or [None])[0]
            values.append(f"box {int(content.read('AXValue'))}" if content and content.read("AXRole") == "AXCheckBox" else cell.read("AXValue") or "")
        given[row] = values
    return given


def wanted(item):
    number, name, _, _, calculated = item["values"]
    record = int(number.replace(",", ""))  # AreaList separates the thousands.
    return [number, name, f"box {int(record % 2 == 0)}", "", calculated]


def differences(window, state):
    """Rows whose settled cells are not what AreaList shows."""
    shown = {item["row"]: wanted(item) for item in state["shown"]}
    table = window.find("/Lines")
    if not shown:
        return [] if table and not table.count("AXRows") else ["rows of an empty list"]
    if table is None or table.count("AXRows") != state["facts"]["rows"]:
        return ["row count", table and table.count("AXRows"), state["facts"]["rows"]]
    entry = state["facts"]["entry"]
    deadline = time.monotonic() + 8
    while True:
        given = cells(window, shown)
        wrong = [[row, want, given.get(row)] for row, want in shown.items()
                 if [g for i, g in enumerate(given.get(row) or []) if not (entry and i in (1, 3))] != [w for i, w in enumerate(want) if not (entry and i in (1, 3))]]
        if not wrong or time.monotonic() > deadline:
            return wrong


def moved(window, do):
    """Straight after a change: how long a client still gets a value from before it, in seconds, and what."""
    began, last, old = time.monotonic(), 0, []
    now = do(shown=True)["shown"]
    while not all(item["values"][0] and item["values"][4] for item in now) and time.monotonic() - began < 5:
        now = do(shown=True)["shown"]
    shown = {item["row"]: wanted(item) for item in now}
    while time.monotonic() - began < 3:
        asked = time.monotonic() - began
        for row, values in cells(window, list(shown)[:4]).items():
            bad = [[row, shown[row][i], value] for i, value in enumerate(values) if value is not None and value != shown[row][i]]
            if bad:
                last, old = asked, bad
    return round(last, 2), old


class Results(list):
    def __init__(self, label):
        super().__init__()
        self.label, self.lags = label, {}


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--server", type=Path, required=True)
    parser.add_argument("--run", action="store_true")
    parser.add_argument("--area-list-plugin", type=Path, default=find_alp_plugin())
    parser.add_argument("--records", type=int, nargs="+", default=[300, 3000])
    parser.add_argument("--mode", choices=("interpreted", "compiled"), action="append", help="default: both")
    parser.add_argument("--arch", choices=("arm64", "x86_64"), default="arm64")
    args = parser.parse_args()
    if not args.run or not ax.trusted() or not args.area_list_plugin:
        parser.error("--run, Accessibility permission and AreaList Pro are required")
    if subprocess.run(["pgrep", "-x", "4D"], capture_output=True).returncode == 0:
        parser.error("Close 4D before launching this owned fixture")
    report, passed = {}, True
    for records in args.records:
        project = base.prepare(args.server.expanduser().resolve(), args.area_list_plugin.expanduser().resolve(), BUILD / "AccessibilityBridge.bundle",
                               [BUILD / "AccessibilityBridge.4dbase", BUILD / "AccessibilityBridge_ALP.4dbase"], False, arrays={},
                               startup=STARTUP.replace("//COUNT", str(records)), form=FORM, objects=OBJECTS, catalog=catalog(), extra=METHODS, events=EVENTS)
        for mode in args.mode or ("interpreted", "compiled"):
            results = Results(f"{records} records {mode} {args.arch}")
            plain = play(project, mode == "compiled", args.arch, False, results)
            read = play(project, mode == "compiled", args.arch, True, results)
            for (name, alone), (_, watched) in zip(plain, read):
                # The form's own timer counts the time a run took, not what ran in it.
                for facts in (alone, watched):
                    facts["counts"] = {k: v for k, v in facts["counts"].items() if not k.startswith("form 27")}
                odd = {key: [alone.get(key), watched.get(key)] for key in alone if alone.get(key) != watched.get(key)}
                same = {k: v for k, v in odd.items() if k not in ("counts", "calls")}
                ok = not same
                results.append({"passed": ok, "name": f"{name}: record, selection and locks", "detail": same})
                print(f"{'PASS' if ok else 'FAIL'}: {results.label}: {name}: record, selection, locks are as without a reader" + ("" if ok else f" {same}"), flush=True)
                ran = {k: v for k, v in odd.items() if k in ("counts", "calls")}
                results.append({"passed": not ran, "name": f"{name}: application code", "detail": ran})
                print(f"{'FAIL' if ran else 'PASS'}: {results.label}: {name}: the application's code ran as without a reader" + (f" {ran}" if ran else ""), flush=True)
            ok = len(plain) == len(read) == len(STEPS) + 1
            results.append({"passed": ok, "name": "every step ran in both"})
            report[results.label] = list(results)
            print("Old values last seen, seconds after each change:", json.dumps(results.lags), flush=True)
            passed = passed and all(item["passed"] for item in results)
    (BUILD / "alp-fields-report.json").write_text(json.dumps(report, indent=2) + "\n")
    print("PASS" if passed else "FAIL", json.dumps({k: f"{sum(i['passed'] for i in v)}/{len(v)}" for k, v in report.items()}))
    raise SystemExit(0 if passed else 1)


if __name__ == "__main__":
    main()
