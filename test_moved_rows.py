#!/usr/bin/env python3
"""Check that an action on a list row reaches the record the client read, or nothing.

Where a list has no keys of its own, a row's key is its place. The application sorts such a list and
a client at once acts on a row it read before: selects it, presses it, opens a cell, sets a value and
ticks a checkbox. Nothing may change, the row must be read again, and the same request on the row
read again must work the first time. On a list that has not changed, the same actions must all work:
on rows that look the same, beside a calculated column and on a row just edited. In a list with
configured keys, an action reaches the record read or nothing. A row edited earlier, or whose menu
was opened, is compared whole once it has been read again. The comparison's limits are checked too:
a row nobody read, and the rows a selection adds after its first 32, are acted on by place.

    python3 test_moved_rows.py --server "/Applications/4D/4D Server.app" --run [--kind lbarray]
"""
import argparse
import json
from pathlib import Path
import subprocess
import time
import uuid

from build_component import BUILD, find_alp_plugin
import test_alp_password as base
from test_alp_password import ax, wait_for_start, wake

ROWS = 40
# Columns: number, name (typed into), done (a checkbox), same (one text in every row), calculated,
# and in a list box of arrays flag (a pop-up menu).
ALP, BOXES = ("alparray", "alpfields", "alpkeyed"), ("lbarray", "lbcollection", "lbentity", "lbselection", "lbkeyed")
EDITED = ("alparray", "alpkeyed", "lbarray", "lbcollection", "lbkeyed")
KEYED = ("alpkeyed", "lbkeyed")
ARRAYS = {"aNumber": "LONGINT", "aName": "TEXT", "aDone": "BOOLEAN", "aSame": "TEXT", "aCalc": "TEXT", "aId": "TEXT", "aSel": "BOOLEAN", "aFlag": "BOOLEAN"}
STARTUP = """var $i; $window : Integer
ON ERR CALL("PwError")
TRUNCATE TABLE([Card])
For ($i; 1; 40)
 CREATE RECORD([Card])
 [Card]key:=$i
 [Card]number:=Choose($i=12; 11; $i)  // Rows 11 and 12 look the same.
 [Card]name:="Name "+String([Card]number; "00")
 [Card]done:=([Card]number%2=0)
 [Card]same:="Same"
 SAVE RECORD([Card])
End for
UNLOAD RECORD([Card])
READ ONLY([Card])
Load(False)
$window:=Open form window("Hidden"; Plain form window)
DIALOG("Hidden"; New object("note"; "Ordinary note"; "rows"; New collection; "picked"; New collection))
QUIT 4D
"""
METHODS = {
    "Load": """#DECLARE($down : Boolean)
ALL RECORDS([Card])
If ($down)
 ORDER BY([Card]; [Card]key; <)
Else
 ORDER BY([Card]; [Card]key; >)
End if
SELECTION TO ARRAY([Card]number; aNumber; [Card]name; aName; [Card]done; aDone; [Card]same; aSame; [Card]key; aKeys)
ARRAY TEXT(aId; Size of array(aKeys))
ARRAY TEXT(aCalc; Size of array(aKeys))
ARRAY BOOLEAN(aSel; Size of array(aKeys))
ARRAY BOOLEAN(aFlag; Size of array(aKeys))
var $i : Integer
For ($i; 1; Size of array(aKeys))
 aId{$i}:="id"+String(aKeys{$i})
 aCalc{$i}:="Twice "+String(aNumber{$i}*2)
End for
""",
    # The application turns its list round, as a sort or a new selection does.
    "Turn": """var $e : Integer
Case of
 : ((Form.kind="alparray") | (Form.kind="alpkeyed") | (Form.kind="lbarray") | (Form.kind="lbkeyed"))
  Form.down:=Not(Form.down)
  If (Form.down)
   SORT ARRAY(aKeys; aNumber; aName; aDone; aSame; aCalc; aId; aSel; aFlag; <)
  Else
   SORT ARRAY(aKeys; aNumber; aName; aDone; aSame; aCalc; aId; aSel; aFlag; >)
  End if
 : (Form.kind="lbcollection")
  Form.rows:=Form.rows.reverse()
 : (Form.kind="lbentity")
  Form.down:=Not(Form.down)
  Form.rows:=ds.Card.all().orderBy("key "+Choose(Form.down; "desc"; "asc"))
 Else
  Form.down:=Not(Form.down)
  If (Form.down)
   ORDER BY([Card]; [Card]key; <)
  Else
   ORDER BY([Card]; [Card]key; >)
  End if
End case
If (Position("alp"; Form.kind)=1)
 AL_SetAreaLongProperty(Form.area; ALP_Area_UpdateData; 0)
End if
""",
    # A sort by header moves the arrays the list shows; the record keys follow from one of them.
    "Resync": "var $i : Integer\nFor ($i; 1; Size of array(aKeys))\n aKeys{$i}:=Num(aId{$i})\nEnd for\n",
    # Two records change places, and no other row moves.
    "Swap": """#DECLARE($a : Integer; $b : Integer)
var $key; $number : Integer
var $name; $calc; $id : Text
var $done : Boolean
$key:=aKeys{$a}
$number:=aNumber{$a}
$name:=aName{$a}
$calc:=aCalc{$a}
$id:=aId{$a}
$done:=aDone{$a}
aKeys{$a}:=aKeys{$b}
aNumber{$a}:=aNumber{$b}
aName{$a}:=aName{$b}
aCalc{$a}:=aCalc{$b}
aId{$a}:=aId{$b}
aDone{$a}:=aDone{$b}
aKeys{$b}:=$key
aNumber{$b}:=$number
aName{$b}:=$name
aCalc{$b}:=$calc
aId{$b}:=$id
aDone{$b}:=$done
If (Position("alp"; Form.kind)=1)
 AL_SetAreaLongProperty(Form.area; ALP_Area_UpdateData; 0)
End if
""",
    "Clear": """var $e : Integer
ARRAY LONGINT($none; 0)
If (Position("alp"; Form.kind)=1)
 $e:=AL_SetObjects(Form.area; ALP_Object_Selection; $none)
Else
 LISTBOX SELECT ROW(*; "Lines"; 0; lk remove from selection)
End if
""",
    "Leave": """If (Position("alp"; Form.kind)=1)
 AL_SetAreaLongProperty(Form.area; ALP_Area_EntryExit; 1)
End if
GOTO OBJECT(*; "Note")
""",
    "Calculate": """#DECLARE($area : Integer; $column : Integer; $kind : Integer; $values : Pointer; $first : Integer; $count : Integer)
var $i : Integer
ARRAY LONGINT($numbers; 0)
calls:=calls+1
SELECTION RANGE TO ARRAY($first; $first+$count-1; [Card]number; $numbers)
For ($i; 1; Size of array($numbers))
 $values->{$i}:="Twice "+String($numbers{$i}*2)
End for
""",
    # The application's own account: records selected, each record's name and checkbox, the open editor.
    "Facts": """#DECLARE() -> $f : Object
var $e; $i; $row : Integer
var $item : Object
var $saved : Text
ARRAY LONGINT($sel; 0)
ARRAY LONGINT($k; 0)
$f:=New object("selected"; New collection; "names"; New object; "done"; New object; "flags"; New object; "order"; New collection; "calls"; calls; "editing"; False; "text"; "")
If (Position("alp"; Form.kind)=1)
 $f.editing:=AL_GetAreaLongProperty(Form.area; ALP_Area_EntryInProgress)=1
 If ($f.editing)
  $f.text:=AL_GetAreaTextProperty(Form.area; ALP_Area_EntryText)
  $f.row:=AL_GetAreaLongProperty(Form.area; ALP_Area_EntryRow)
 End if
 $e:=AL_GetObjects(Form.area; ALP_Object_Selection; $sel)
Else
 $f.editing:=Is editing text & (OBJECT Get name(Object with focus)#"Note")
 If ($f.editing)
  $f.text:=Get edited text
 End if
End if
Case of
 : ((Form.kind="alparray") | (Form.kind="alpkeyed") | (Form.kind="lbarray") | (Form.kind="lbkeyed"))
  For ($i; 1; Size of array(aKeys))
   $f.order.push(aKeys{$i})
   $f.names[String(aKeys{$i})]:=aName{$i}
   $f.done[String(aKeys{$i})]:=aDone{$i}
   $f.flags[String(aKeys{$i})]:=aFlag{$i}
   If (Position("lb"; Form.kind)=1)
    If (aSel{$i})
     $f.selected.push(aKeys{$i})
    End if
   End if
  End for
  For ($i; 1; Size of array($sel))
   $f.selected.push(aKeys{$sel{$i}})
  End for
 : (Form.kind="lbcollection")
  $f.selected:=Form.picked.extract("key")
  For each ($item; Form.rows)
   $f.order.push($item.key)
   $f.names[String($item.key)]:=$item.name
   $f.done[String($item.key)]:=$item.done
  End for each
 : (Form.kind="lbentity")
  $f.order:=Form.rows.extract("key")
  If (Form.picked#Null)
   $f.selected:=Form.picked.extract("key")
  End if
 Else
  SELECTION TO ARRAY([Card]key; $k)
  ARRAY TO COLLECTION($f.order; $k)
  If (Form.kind="alpfields")
   For ($i; 1; Size of array($sel))
    $f.selected.push($k{$sel{$i}})
   End for
  Else
   COPY NAMED SELECTION([Card]; "keep")
   USE SET("LinesSet")
   SELECTION TO ARRAY([Card]key; $k)
   ARRAY TO COLLECTION($f.selected; $k)
   USE NAMED SELECTION("keep")
   CLEAR NAMED SELECTION("keep")
  End if
End case
""",
    "Compiler_Moved": "ARRAY LONGINT(aKeys; 0)\nC_LONGINT(calls)\nC_BOOLEAN(Load; $1)\nC_LONGINT(Swap; $1; $2)\nC_OBJECT(Facts; $0)\nC_LONGINT(Calculate; $1; $2; $3; $5; $6)\nC_POINTER(Calculate; $4)\n",
}
CONFIGURE = {
    "lbkeyed": 'New object("kind"; "array"; "keyColumn"; "ColId")',
    "alpkeyed": 'New object("kind"; "areaList"; "keys"; ->aId)',
}
FORM = """var $error; $i : Integer
var $area : Pointer
var $file : 4D.File
var $command : Object
var $formula : Text
Case of
 : (Form event code=On Load)
  calls:=0
  Form.kind:="//KIND"
  Form.down:=False
  If (Form.kind="lbcollection")
   For ($i; 1; Size of array(aKeys))
    Form.rows.push(New object("key"; aKeys{$i}; "number"; aNumber{$i}; "name"; aName{$i}; "done"; aDone{$i}; "same"; "Same"; "calc"; aCalc{$i}))
   End for
  End if
  If (Form.kind="lbentity")
   Form.rows:=ds.Card.all().orderBy("key asc")
   Form.picked:=ds.Card.newSelection()
  End if
//LOAD
  GOTO OBJECT(*; "Note")
  SET TIMER(2)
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
   Form.reply.facts:=Facts
   File("/RESOURCES/reply.tmp").setText(JSON Stringify(Form.reply))
   $file:=File("/RESOURCES/reply.tmp").moveTo(Folder("/RESOURCES"); "reply.json")
  End if
  If (Not(File("/RESOURCES/state.json").exists))
   File("/RESOURCES/state.json").setText(JSON Stringify(New object("compiled"; Is compiled mode)))
  End if
End case
"""


def load_area(kind):
    lines = ['$area:=OBJECT Get pointer(Object named; "Lines")', "Form.area:=$area->"]
    fields = kind == "alpfields"
    for i, name in enumerate(("number", "name", "done", "same", "calc", "id"), 1):
        if fields and name == "id":
            break
        if fields:
            lines.append('$error:=AL_AddCalculatedColumn(Form.area; Is text; "Calculate")' if name == "calc" else f"$error:=AL_AddColumn(Form.area; ->[Card]{name})")
        else:
            lines.append(f'$error:=AL_SetArraysNam(Form.area; {i}; 1; "a{name.capitalize()}")')
        lines += [f'AL_SetColumnTextProperty(Form.area; {i}; ALP_Column_HeaderText; "{name.capitalize()}")', f"AL_SetColumnRealProperty(Form.area; {i}; ALP_Column_Width; 90)",
                  f"AL_SetColumnLongProperty(Form.area; {i}; ALP_Column_Enterable; {int(name in ('name', 'done') and not fields)})"]
    lines += ["AL_SetColumnLongProperty(Form.area; 3; ALP_Column_DisplayControl; 0)", "AL_SetAreaLongProperty(Form.area; ALP_Area_SelNone; 1)", "AL_SetAreaLongProperty(Form.area; ALP_Area_SelMultiple; 1)", "AL_SetAreaLongProperty(Form.area; ALP_Area_EntryClick; 2)"]
    return "".join(f"  {line}\n" for line in lines)


def listbox(kind):
    source = {"lbcollection": "This.{}", "lbentity": "This.{}", "lbselection": "[Card]{}"}.get(kind)
    names = ["number", "name", "done", "same"] + (["calc"] if kind in ("lbarray", "lbkeyed", "lbcollection") else []) + (["id", "flag"] if kind in ("lbarray", "lbkeyed") else [])
    columns = []
    for name in names:
        column = {"name": f"Col{name.capitalize()}", "dataSource": source.format(name) if source else f"a{name.capitalize()}", "width": 90, "enterable": name in ("name", "done") and kind in EDITED,
                  "header": {"name": f"Head{name.capitalize()}", "text": name.capitalize()}}
        if name == "flag":
            column |= {"enterable": True, "dataSourceTypeHint": "boolean", "controlType": "popup", "booleanFormat": "Yes;No"}
        if name == "done":
            column |= {"dataSourceTypeHint": "boolean", "controlType": "checkbox"}
        columns.append(column)
    box = {"type": "listbox", "left": 10, "top": 45, "width": 610, "height": 300, "scrollbarVertical": "visible", "selectionMode": "multiple", "columns": columns}
    if kind == "lbselection":
        return {**box, "listboxType": "currentSelection", "table": 1, "highlightSet": "LinesSet"}
    if kind in ("lbcollection", "lbentity"):
        return {**box, "listboxType": "collection", "dataSource": "Form.rows", "selectedItemsSource": "Form.picked"}
    return {**box, "listboxType": "array", "dataSource": "aSel"}


def catalog():
    table, fields = uuid.uuid4().hex.upper(), [("key", 4), ("number", 4), ("name", 10), ("done", 1), ("same", 10)]
    ids = {name: uuid.uuid4().hex.upper() for name, _ in fields}
    body = "".join(f'<field name="{name}" uuid="{ids[name]}" type="{kind}" id="{i}"' + (' limiting_length="40"' if kind == 10 else "")
                   + (' unique="true"' if name == "key" else "") + ' never_null="true"/>' for i, (name, kind) in enumerate(fields, 1))
    return ('<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE base SYSTEM "http://www.4d.com/dtd/2007/base.dtd">\n'
            f'<base name="HiddenText" uuid="{uuid.uuid4().hex.upper()}" collation_locale="en"><schema name="DEFAULT_SCHEMA"/>'
            f'<table name="Card" uuid="{table}" id="1">{body}<primary_key field_name="key" field_uuid="{ids["key"]}"/></table></base>\n')


def run(project, compiled, kind, results, arch="arm64"):
    label, resources, serial = f"{kind} {'compiled' if compiled else 'interpreted'}{' Rosetta' if arch == 'x86_64' else ''}", base.FIXTURE / "Resources", [0]
    for path in [*resources.glob("*.json"), *resources.glob("*.tmp")]:
        path.unlink()

    def check(condition, message, detail=None):
        results.append({"case": label, "passed": bool(condition), "name": message, **({} if condition else {"detail": str(detail)[:600]})})
        print(f"{'PASS' if condition else 'FAIL'}: {label}: {message}" + ("" if condition else f" {str(detail)[:600]}"), flush=True)
        return condition

    def load(name):
        try:
            return json.loads((resources / name).read_text(encoding="utf-8-sig"))
        except (OSError, ValueError):
            return {}

    def do(*formulas):
        serial[0] += 1
        (resources / "reply.json").unlink(missing_ok=True)
        (resources / "command.tmp").write_text(json.dumps({"id": serial[0], "do": formulas}))
        (resources / "command.tmp").rename(resources / "command.json")
        end = time.time() + 30
        while load("reply.json").get("id") != serial[0]:
            assert time.time() < end, f"No reply: {formulas} {load('error.json')}"
            time.sleep(0.002)
        return load("reply.json")["facts"]

    data = base.FIXTURE / "synthetic.4dd"
    process = base.launch(project, compiled, arch, data=("--data", str(data), *([] if data.exists() else ["--create-data"])))
    try:
        app = ax.application(process.pid)
        ax.wait_for(lambda: app.read("AXWindows"), "4D opened no window", timeout=120)
        time.sleep(1)
        app.set_boolean("AXFrontmost", True)
        time.sleep(1)
        wait_for_start(process, project, lambda: load("state.json"), BUILD, timeout=120, awake=False, area_list_demo=kind in ALP,
                       **({"area_list_title": base.demo_title()} if kind in ALP else {}))
        window = next(w for w in app.read("AXWindows") if w.read("AXTitle") == base.TITLE)
        wake(process)

        def table():
            return window.find("/Lines")

        ax.wait_for(lambda: (t := table()) and t.count("AXRows") == ROWS, "The list has no rows", timeout=40)
        titles = ax.wait_for(lambda: [k.read("AXHeader") and (k.read("AXHeader").read("AXTitle") or k.read("AXHeader").read("AXDescription")) for k in table().read("AXColumns") or []], "No columns", timeout=20)
        place = {name: titles.index(name.capitalize()) for name in ("number", "name", "done", "same")}

        # Which kind of key the rows have decides what may happen below.
        named = table().cell(0, 2).read("AXIdentifier")
        check(("/cell/id3/" in named) == (kind in KEYED) and ("/cell/3/" in named) == (kind not in KEYED), f"rows are keyed by {'record' if kind in KEYED else 'place'}", named)

        def number(key):
            return 11 if key == 12 else key

        def text(row, name):
            return table().cell(place[name], row).read("AXValue")

        def settled(facts):
            """Every row on screen shows the application's order."""
            return all(text(row, "number") == str(number(facts["order"][row])) and text(row, "name") == facts["names"].get(str(facts["order"][row]), text(row, "name")) for row in range(12))

        def fresh():
            do("Leave", "Clear", "AL_SetAreaRealProperty(Form.area; ALP_Area_ScrollTop; 0)" if kind in ALP else 'OBJECT SET SCROLL POSITION(*; "Lines"; 1; *)')
            time.sleep(0.8)
            facts = do()
            ax.wait_for(lambda: settled(facts), "The list did not settle", timeout=20)
            time.sleep(1.2)
            return facts

        def select(row):
            current = table()
            return current.set_elements("AXSelectedRows", current.slice("AXRows", row, 1))

        def outcome(row, key, wanted):
            """Each action on the elements the client has now, with what is true once it has worked."""
            k, current = str(key), table()
            rows, numbered, named, done = current.slice("AXRows", row, 1), *(current.cell(place[n], row) for n in ("number", "name", "done"))
            box = done.read("AXChildren")[0]
            return {"select": (lambda: current.set_elements("AXSelectedRows", rows), lambda f: f["selected"] == [key]),
                    "press": (lambda: numbered.press(), lambda f: f["selected"] == [key]),
                    "open": (lambda: named.press(), lambda f: f["editing"] and f["text"] == wanted["names"][k]),
                    "set": (lambda: named.set_text("Changed"), lambda f: f["editing"] and f["text"] == "Changed"),
                    "tick": (lambda: box.press(), lambda f: f["done"][k] != wanted["done"][k])}

        def worked(condition, timeout=6):
            end, began = time.time() + timeout, time.time()
            while time.time() < end:
                if condition(facts := do()):
                    return round(time.time() - began, 2), facts
                time.sleep(0.05)
            return None, facts

        # Nobody has read rows 17 to 32 yet, so there is nothing to compare: the action goes by place.
        if kind not in KEYED:
            do("Turn")
            time.sleep(1.5)
            facts = do()
            select(23)
            reached = worked(lambda f: f["selected"] == [facts["order"][23]])
            check(reached[0] is not None, "a row nobody read is selected by place", reached[1]["selected"])
            do("Turn")
        names = ("select", "press") + (("open", "set", "tick") if kind in EDITED else ())
        # An unchanged list: every action works, asked once.
        for name in names:
            for row in (3, 10, 11):
                facts = fresh()
                key = facts["order"][row]
                act, done = outcome(row, key, facts)[name]
                code = act()
                seconds, after = worked(done)
                check(code == 0 and seconds is not None, f"unchanged list: {name} row {row + 1}", [code, key, after["selected"], after["editing"], after["text"]])
                if name == "tick":
                    # A checkbox is refused while the client still has its old state, so wait to read the new one.
                    box = lambda: int(table().cell(place["done"], row).read("AXChildren")[0].read("AXValue"))
                    ax.wait_for(lambda: box() == int(not facts["done"][str(key)]), "The new state was not read", timeout=10)
                    act()
                    check(worked(lambda f: f["done"][str(key)] == facts["done"][str(key)])[0] is not None, f"unchanged list: tick row {row + 1} again")
                    select(row)
                    check(worked(lambda f: f["selected"] == [key])[0] is not None, f"unchanged list: select row {row + 1} just ticked")
                if name == "set":
                    do("Leave")
                    # An action asked for as the editor closes can be dropped, before this check is reached.
                    for _ in range(4):
                        select(row)
                        seconds, after = worked(lambda f: f["selected"] == [key], timeout=0.4)
                        if seconds is not None:
                            break
                    check(seconds is not None and after["names"][str(key)] == "Changed", f"unchanged list: select row {row + 1} just typed into", [after["selected"], after["names"][str(key)]])
                    fresh()
                    table().cell(place["name"], row).set_text(facts["names"][str(key)])
                    worked(lambda f: f["editing"] and f["text"] == facts["names"][str(key)])
        # A row off screen. A list of fields has no values for it, and must not load its record to check it.
        facts = fresh()
        key = facts["order"][34]
        ax.wait_for(lambda: text(34, "number") == ("35" if kind != "alpfields" else None), "The row off screen was not read", timeout=10)
        select(34)
        check(worked(lambda f: f["selected"] == [key])[0] is not None, "unchanged list: select row 35, off screen")
        # A moved list.
        for name in names:
            for row in (2, 8):
                before = fresh()
                key = before["order"][row]
                act = outcome(row, key, before)[name][0]
                do("Turn")
                code = act()
                sent = time.time()
                if kind in KEYED:
                    # The record's key moved with it: the action reaches that record, or is dropped with the old order.
                    time.sleep(2.5)
                    after = do()
                    others = [k for k in before["done"] if k != str(key) and (after["done"][k] != before["done"][k] or after["names"][k] != before["names"][k])]
                    right = after["selected"] in ([], [key]) and not others and (not after["editing"] or after["text"] in (before["names"][str(key)], "Changed"))
                    check(right, f"moved list with keys: {name} reaches no other record", [key, after["selected"], after["text"], others])
                    continue
                want = before["order"][::-1]
                ax.wait_for(lambda: text(row, "number") == str(number(want[row])) and text(row, "name") == before["names"].get(str(want[row]), text(row, "name")), "The row was not read again", timeout=10)
                again = round(time.time() - sent, 2)
                time.sleep(1)
                after = do()
                same = after["order"] == want and not after["selected"] and not after["editing"] and after["names"] == before["names"] and after["done"] == before["done"]
                check(same, f"moved list: {name} row {row + 1} changes nothing", [key, want[row], after["selected"], after["editing"], after["text"]])
                check(again < 2, f"moved list: the row is read again within 2 s ({again} s)")
                retry, done = outcome(row, want[row], after)[name]
                check(retry() == 0 and worked(done)[0] is not None, f"moved list: {name} works the first time on the row read again", do()["selected"])
        if kind in EDITED and kind not in KEYED:
            # A row edited earlier and read again since. What replaces it has one value in common with it.
            def menu():
                found = [e for e in table().cell(titles.index("Flag"), 2).read("AXChildren")[0].read("AXChildren") or [] if isinstance(e, ax.Element)]
                return found and found[0]

            for name in ("set", "tick") + (("menu",) if kind == "lbarray" else ()):
                for reads in (True, False):
                    before = fresh()
                    key = str(before["order"][2])
                    if name == "menu":
                        control = table().cell(titles.index("Flag"), 2).read("AXChildren")[0]
                        old = control.read("AXValue")
                        control.press()
                        choices = ax.wait_for(menu, "The menu did not open", timeout=5)
                        time.sleep(1)
                        next(e for e in choices.read("AXChildren") if isinstance(e, ax.Element) and e.read("AXTitle") != old).press()
                        done = lambda f: f["flags"][key] != before["flags"][key]
                    else:
                        act, done = outcome(2, before["order"][2], before)[name]
                        act()
                    check(worked(done)[0] is not None, f"edited row: {name} works")
                    do("Leave")
                    if reads:
                        now = lambda: {"set": lambda: text(2, "name") == "Changed", "tick": lambda: int(table().cell(place["done"], 2).read("AXChildren")[0].read("AXValue")) == int(not before["done"][key]),
                                       "menu": lambda: table().cell(titles.index("Flag"), 2).read("AXChildren")[0].read("AXValue") != old}[name]()
                        ax.wait_for(now, "The edited row was not read again", timeout=10)
                    time.sleep(1.5)  # Without reading: the bridge itself must read the row again.
                    do("Clear")  # Opening a cell of a list box also selects its row.
                    time.sleep(0.5)
                    do("Turn")
                    select(2)
                    time.sleep(1.5)
                    after = do()
                    check(after["order"] == before["order"][::-1] and not after["selected"],
                          f"edited row ({name}), {'read again' if reads else 'not read by the client'}, then another record there: selecting it changes nothing", after["selected"])
        if kind in ("alparray", "lbarray"):
            # Of a selection of many rows, the first 32 it adds are compared.
            for spot, compared in ((32, True), (33, False)):
                before = fresh()
                for row in range(ROWS):
                    ax.wait_for(lambda: text(row, "number") == str(number(before["order"][row])), "A row was not read", timeout=10)
                current = table()
                rows = current.slice("AXRows", 0, 38)
                do(f"Swap({spot}; 40)")
                current.set_elements("AXSelectedRows", rows)
                if compared:
                    time.sleep(2)
                    check(not do()["selected"], "38 rows selected, the 32nd now another record: nothing changes", do()["selected"])
                else:
                    now = do()["order"][:38]
                    check(worked(lambda f: sorted(f["selected"]) == sorted(now))[0] is not None and before["order"][39] in now, "38 rows selected, the 33rd now another record: selected by place", do()["selected"])
                do(f"Swap({spot}; 40)")
        if kind == "lbarray":
            # A sort by header also changes the header, so the values read before it are dropped at once: a
            # client can act while the row says only that it is loading.
            before = fresh()
            act = outcome(2, before["order"][2], before)["select"][0]
            cell = table().cell(place["number"], 2)
            after = do('LISTBOX SORT COLUMNS(*; "Lines"; 1; <)', "Resync")
            ax.wait_for(lambda: cell.read("AXValue") == "Loading", "The row never said that it is loading", timeout=5)
            act()
            time.sleep(2)
            check(after["order"][2] != before["order"][2] and not do()["selected"], "sorted by header: selecting a row that is loading changes nothing", do()["selected"])
            ax.wait_for(lambda: text(2, "number") == str(number(after["order"][2])), "The row was not read again", timeout=10)
            check(select(2) == 0 and worked(lambda f: f["selected"] == [after["order"][2]])[0] is not None, "sorted by header: selecting works the first time on the row read again")
        check(not (resources / "error.json").exists(), "the fixture reports no error", load("error.json"))
    except (AssertionError, RuntimeError, StopIteration, ValueError, IndexError, TypeError) as error:
        check(False, "the run finished", f"{type(error).__name__} {error} {load('error.json')} {[w.read('AXTitle') for w in ax.application(process.pid).read('AXWindows') or []] if process.poll() is None else process.returncode}")
    finally:
        if process.poll() is None:
            process.terminate()
            process.wait(timeout=30)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--server", type=Path, required=True)
    parser.add_argument("--run", action="store_true")
    parser.add_argument("--area-list-plugin", type=Path, default=find_alp_plugin())
    parser.add_argument("--kind", choices=ALP + BOXES, action="append", help="default: all")
    parser.add_argument("--mode", choices=("interpreted", "compiled"), action="append", help="default: both")
    parser.add_argument("--intel", action="store_true", help="Run 4D under Rosetta")
    parser.add_argument("--kit", type=Path, help="Run a released kit's packages instead of build/")
    args = parser.parse_args()
    if not args.run or not ax.trusted() or not args.area_list_plugin:
        parser.error("--run, Accessibility permission and AreaList Pro are required")
    if subprocess.run(["pgrep", "-x", "4D"], capture_output=True).returncode == 0:
        parser.error("Close 4D before launching this owned fixture")
    package = lambda name: next(args.kit.rglob(name)) if args.kit else BUILD / name
    results = []
    for kind in args.kind or ALP + BOXES:
        extra = dict(METHODS)
        if kind in CONFIGURE:
            extra["AXB_Configure"] = f'//%attributes = {{"shared":true}}\n#DECLARE($form : Text) -> $options : Object\n$options:=New object("grids"; New object("Lines"; {CONFIGURE[kind]}))\n'
            extra["Compiler_Moved"] += "C_TEXT(AXB_Configure; $1)\nC_OBJECT(AXB_Configure; $0)\n"
        objects = None if kind in ALP else {"Note": {"type": "input", "dataSource": "Form.note", "left": 10, "top": 10, "width": 200, "height": 22}, "Lines": listbox(kind)}
        project = base.prepare(args.server.resolve(), args.area_list_plugin.resolve(), package("AccessibilityBridge.bundle"), [package("AccessibilityBridge.4dbase"), package("AccessibilityBridge_ALP.4dbase")],
                               False, arrays=ARRAYS, startup=STARTUP, form=FORM.replace("//KIND", kind).replace("//LOAD\n", load_area(kind) if kind in ALP else ""), objects=objects, catalog=catalog(), extra=extra)
        for mode in args.mode or ("interpreted", "compiled"):
            run(project, mode == "compiled", kind, results, "x86_64" if args.intel else "arm64")
    (BUILD / "moved-rows-report.json").write_text(json.dumps(results, indent=2) + "\n")
    failed = [item for item in results if not item["passed"]]
    print("FAIL" if failed else "PASS", f"{len(results) - len(failed)} of {len(results)}")
    raise SystemExit(1 if failed else 0)


if __name__ == "__main__":
    main()
