#!/usr/bin/env python3
"""Check the cells of AreaList Pro areas on forms with no bridge code or configuration.

One form holds a list of arrays, a list of database fields and, in a subform, a third list. The
test compares the published rows, columns, headers, values, positions, selection and open editor
with AreaList's own getters, and the position of cells with the row and column AreaList reports
under the mouse pointer. It does so as the list is sorted, scrolled, hidden rows and columns, moved
and locked columns, with checkboxes, and with a cell open for typing. Reading must not scroll,
select, load a record or run the calculated column's method for rows AreaList has not drawn.

    python3 build_component.py --area-list ...
    python3 test_alp_cells.py --server "/Applications/4D/4D Server.app" --run [--rows 120 3000 10000]
"""
import argparse
import ctypes as c
import json
from pathlib import Path
import subprocess
import sys
import time
import uuid

from build_component import BUILD, ROOT, find_alp_plugin

sys.path.insert(0, str(ROOT / "tests"))
import mac_ax as ax
import test_alp_password as base
from fixture_desktop import wait_for_start, wake

ARRAYS = {"aCode": "TEXT", "aItem": "TEXT", "aCount": "LONGINT", "aPrice": "REAL", "aShip": "BOOLEAN", "aState": "LONGINT",
          "aHidden": "TEXT", "aNote": "TEXT", "aCalc": "TEXT", "aStyled": "TEXT", "aPart": "TEXT"}
MAIN = list(ARRAYS)[:10]
TITLES = ["Code", "Item", "Count", "Price", "Ship", "State", "Hidden", "Note", "Calculated", "Styled"]
SHIP, STATE, HIDDEN, NOTE = 5, 6, 7, 8


def startup(rows):
    return ("var $i; $window : Integer\nON ERR CALL(\"PwError\")\ncalcRows:=0\n"
            + "".join(f"ARRAY {kind}({name}; {5 if name == 'aPart' else rows})\n" for name, kind in ARRAYS.items())
            + f"""For ($i; 1; {rows})
 aCode{{$i}}:="C"+String($i; "000000")
 aItem{{$i}}:="Item "+String({rows}+1-$i; "000000")
 aCount{{$i}}:=$i%7
 aPrice{{$i}}:=$i*1.5
 aShip{{$i}}:=($i%3=0)
 aState{{$i}}:=$i%3
 aHidden{{$i}}:="marzipan"
 aNote{{$i}}:="Note "+String($i)
 aStyled{{$i}}:="<b>Bold "+String($i)+"</b>"
End for
For ($i; 1; 5)
 aPart{{$i}}:="Part "+String($i)
End for
TRUNCATE TABLE([Card])
For ($i; 1; 80)
 CREATE RECORD([Card])
 [Card]number:=$i
 [Card]name:="Card "+String(81-$i; "000")
 [Card]paid:=($i%2=0)
 SAVE RECORD([Card])
End for
ALL RECORDS([Card])
ORDER BY([Card]; [Card]number)
$window:=Open form window("Hidden"; Plain form window)
DIALOG("Hidden"; New object("note"; "Ordinary note"))
QUIT 4D
""")


FORM = """var $error; $i : Integer
var $area : Pointer
var $file : 4D.File
var $command; $reply : Object
var $formula : Text
ARRAY POINTER($sources; 3)
Case of
 : (Form event code=On Load)
  $area:=OBJECT Get pointer(Object named; "Lines")
  Form.area:=$area->
  For ($i; 1; 10)
   $error:=AL_SetArraysNam(Form.area; $i; 1; Choose($i; ""; """ + "; ".join(f'"{n}"' for n in MAIN) + """))
   AL_SetColumnTextProperty(Form.area; $i; ALP_Column_HeaderText; Choose($i; ""; """ + "; ".join(f'"{n}"' for n in TITLES) + """))
   AL_SetColumnRealProperty(Form.area; $i; ALP_Column_Width; 80)
   AL_SetColumnLongProperty(Form.area; $i; ALP_Column_Enterable; 0)
  End for
  AL_SetColumnTextProperty(Form.area; 4; ALP_Column_Format; "###,##0.00")
  AL_SetColumnLongProperty(Form.area; 5; ALP_Column_DisplayControl; 0)
  AL_SetColumnLongProperty(Form.area; 6; ALP_Column_DisplayControl; 0)
  AL_SetColumnLongProperty(Form.area; 6; ALP_Column_EntryControl; 1)
  AL_SetColumnTextProperty(Form.area; 7; ALP_Column_Format; Char(8226))
  AL_SetColumnLongProperty(Form.area; 8; ALP_Column_Enterable; 1)
  AL_SetColumnLongProperty(Form.area; 9; ALP_Column_Calculated; 1)
  AL_SetColumnTextProperty(Form.area; 9; ALP_Column_Callback; "Calculate")
  AL_SetColumnLongProperty(Form.area; 10; ALP_Column_Attributed; 1)
  AL_SetCellLongProperty(Form.area; 2; 2; ALP_Cell_Invisible; 1)
  AL_SetAreaLongProperty(Form.area; ALP_Area_CompHideCols; 0)
  AL_SetAreaLongProperty(Form.area; ALP_Area_EntryClick; 2)
  $area:=OBJECT Get pointer(Object named; "Cards")
  Form.cards:=$area->
  $sources{1}:=->[Card]number
  $sources{2}:=->[Card]name
  $sources{3}:=->[Card]paid
  Form.fieldsError:=AL_SetObjects(Form.cards; ALP_Object_Columns; $sources)
  For ($i; 1; 3)
   AL_SetColumnTextProperty(Form.cards; $i; ALP_Column_HeaderText; Choose($i; ""; "Number"; "Name"; "Paid"))
   AL_SetColumnRealProperty(Form.cards; $i; ALP_Column_Width; 90)
  End for
  AL_SetColumnLongProperty(Form.cards; 3; ALP_Column_DisplayControl; 0)
  SET TIMER(6)
 : (Form event code=On Timer)
  $file:=File("/RESOURCES/command.json")
  If ($file.exists)
   $command:=JSON Parse($file.getText())
   $file.delete()
   Form.reply:=New object("id"; $command.id)
   For each ($formula; $command.do)
    EXECUTE FORMULA($formula)
   End for each
   If ($command.area#Null)
    Form.reply.vendor:=Vendor(Choose($command.area="Cards"; Form.cards; Form.area))
   End if
   File("/RESOURCES/reply.json").setText(JSON Stringify(Form.reply))
  End if
  If (Not(File("/RESOURCES/state.json").exists))
   File("/RESOURCES/state.json").setText(JSON Stringify(New object("compiled"; Is compiled mode)))
  End if
End case
"""
# AreaList's own account of an area: what it shows, in its order, from its public getters.
VENDOR = """#DECLARE($area : Integer) -> $state : Object
var $error; $i; $row; $number : Integer
var $scrollTop; $height : Real
var $columns; $values : Collection
var $item : Object
var $text : Text
ARRAY LONGINT($grid; 0)
ARRAY LONGINT($selected; 0)
$state:=New object("rows"; AL_GetAreaLongProperty($area; ALP_Area_Rows); "top"; AL_GetAreaLongProperty($area; ALP_Area_TopRow); \\
 "scrollTop"; AL_GetAreaRealProperty($area; ALP_Area_ScrollTop); "scrollLeft"; AL_GetAreaRealProperty($area; ALP_Area_ScrollLeft); \\
 "columns"; New collection; "shown"; New collection; "selected"; New collection; "calculated"; calcRows; \\
 "record"; Selected record number([Card]); "loaded"; Is record loaded([Card]); "row"; 0; "column"; 0)
$error:=AL_GetObjects($area; ALP_Object_Grid; $grid)
For ($i; 1; Size of array($grid))
 $number:=$grid{$i}
 If (AL_GetColumnLongProperty($area; $number; ALP_Column_Visible)=1)
  $state.columns.push(New object("number"; $number; "title"; AL_GetColumnTextProperty($area; $number; ALP_Column_HeaderText)))
 End if
End for
$error:=AL_GetObjects($area; ALP_Object_Selection; $selected)
For ($i; 1; Size of array($selected))
 $state.selected.push($selected{$i})
End for
$height:=AL_GetAreaRealProperty($area; ALP_Area_ListHeight)
For ($row; $state.top; $state.rows)
 If ((AL_GetRowRealProperty($area; $row; ALP_Row_RowOffset)-$state.scrollTop)>=$height)
  break
 End if
 If (AL_GetRowLongProperty($area; $row; ALP_Row_Hide)=0)
  $values:=New collection
  For each ($item; $state.columns)
   $text:=""
   If (AL_GetCellLongProperty($area; $row; $item.number; ALP_Cell_Invisible)=0)
    // This getter returns an error for a cell not drawn yet, where the text getter opens the debugger.
    $error:=AL_GetCellPtrProperty($area; $row; $item.number; ALP_Cell_FormattedValue; ->$text)
   End if
   $values.push($text)
  End for each
  $state.shown.push(New object("row"; $row; "values"; $values))
 End if
End for
If (AL_GetAreaLongProperty($area; ALP_Area_EntryInProgress)=1)
 $state.row:=AL_GetAreaLongProperty($area; ALP_Area_EntryRow)
 $state.column:=AL_GetAreaLongProperty($area; ALP_Area_EntryColumn)
 $state.text:=AL_GetAreaTextProperty($area; ALP_Area_EntryText)
End if
"""
CALCULATE = """#DECLARE($area : Integer; $column : Integer; $kind : Integer; $values : Pointer; $first : Integer; $count : Integer)
var $row : Integer
calcRows:=calcRows+$count
For ($row; $first; $first+$count-1)
 $values->{$row}:="Calculated "+aCode{$row}
End for
"""
HIDE_ROWS = """#DECLARE($hide : Boolean)
var $error : Integer
ARRAY LONGINT($hidden; Size of array(aCode))
If ($hide)
 $hidden{2}:=1
 $hidden{5}:=1
 $hidden{6}:=1
End if
$error:=AL_SetObjects(Form.area; ALP_Object_RowHide; $hidden)
"""
SET_GRID = """#DECLARE($order : Text)
var $numbers : Collection
var $error : Integer
$numbers:=JSON Parse($order)
ARRAY LONGINT($grid; 0)
COLLECTION TO ARRAY($numbers; $grid)
$error:=AL_SetObjects(Form.area; ALP_Object_Grid; $grid)
"""
SUBFORM = """var $error : Integer
var $area : Pointer
If (Form event code=On Load)
 $area:=OBJECT Get pointer(Object named; "Parts")
 $error:=AL_SetArraysNam($area->; 1; 1; "aPart")
 AL_SetColumnTextProperty($area->; 1; ALP_Column_HeaderText; "Part")
 AL_SetColumnRealProperty($area->; 1; ALP_Column_Width; 100)
End if
"""
AREA = {"type": "plugin", "pluginAreaKind": "%AreaListPro", "dataSource": "", "dataSourceTypeHint": "integer", "events": ["onPluginArea"]}
OBJECTS = {"Note": {"type": "input", "dataSource": "Form.note", "left": 10, "top": 10, "width": 200, "height": 22},
           "Lines": {**AREA, "left": 10, "top": 45, "width": 620, "height": 190},
           "Cards": {**AREA, "left": 10, "top": 245, "width": 300, "height": 110},
           "Child": {"type": "subform", "detailForm": "Child", "left": 330, "top": 245, "width": 200, "height": 110}}


def catalog():
    table, fields = uuid.uuid4().hex.upper(), [("number", 4), ("name", 10), ("paid", 1)]
    ids = {name: uuid.uuid4().hex.upper() for name, _ in fields}
    body = "".join(f'<field name="{name}" uuid="{ids[name]}" type="{kind}" id="{i}"'
                   + (' unique="true" never_null="true"' if name == "number" else ' limiting_length="80" never_null="true"' if name == "name" else ' never_null="true"')
                   + "/>" for i, (name, kind) in enumerate(fields, 1))
    return ('<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE base SYSTEM "http://www.4d.com/dtd/2007/base.dtd">\n'
            f'<base name="HiddenText" uuid="{uuid.uuid4().hex.upper()}" collation_locale="en"><schema name="DEFAULT_SCHEMA"/>'
            f'<table name="Card" uuid="{table}" id="1">{body}<primary_key field_name="number" field_uuid="{ids["number"]}"/></table></base>\n')


def move_pointer(x, y):
    class Point(c.Structure):
        _fields_ = [("x", c.c_double), ("y", c.c_double)]
    graphics = c.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
    create = ax.signature(graphics, "CGEventCreateMouseEvent", c.c_void_p, c.c_void_p, c.c_uint32, Point, c.c_uint32)
    post = ax.signature(graphics, "CGEventPost", None, c.c_uint32, c.c_void_p)
    for dx in (3, 1, 0):
        event = create(None, 5, Point(x + dx, y), 0)
        post(1, event)
        ax.release(event)
        time.sleep(0.05)


def screens(pid):
    """What an unexpected 4D error or debugger window says, for a failed run."""
    found = []
    for window in ax.application(pid).read("AXWindows") or []:
        title = window.read("AXTitle") or ""
        if "Error" in title or "Debug" in title:
            ax.capture_window(pid, BUILD / "alp-cells-error.png", title=title)
            found.append(subprocess.check_output([str(BUILD / "read-fixture-screen"), str(BUILD / "alp-cells-error.png")], text=True)[:900])
    return found


def run(project, compiled, rows, arch, report):
    resources = base.FIXTURE / "Resources"
    for path in resources.glob("*.json"):
        path.unlink()
    label = f"{rows} rows {'compiled' if compiled else 'interpreted'} {arch}"
    results = report[label] = {"checks": [], "timings": {}}
    serial = [0]

    def check(condition, message, detail=None):
        results["checks"].append({"passed": bool(condition), "name": message, **({"detail": detail} if not condition else {})})
        print(f"{'PASS' if condition else 'FAIL'}: {label}: {message}" + (f" {detail}" if detail and not condition else ""), flush=True)

    def load(name):
        try:
            return json.loads((resources / name).read_text(encoding="utf-8-sig"))
        except (OSError, ValueError):
            return {}

    def do(*formulas, area="Lines"):
        serial[0] += 1
        (resources / "command.tmp").write_text(json.dumps({"id": serial[0], "do": formulas, "area": area}))
        (resources / "command.tmp").rename(resources / "command.json")
        ax.wait_for(lambda: load("reply.json").get("id") == serial[0], f"No reply: {formulas} {load('error.json')}", timeout=30)
        return load("reply.json")

    data = base.FIXTURE / "synthetic.4dd"
    process = base.launch(project, compiled, arch, ("--data", str(data), *([] if data.exists() else ["--create-data"])))
    try:
        app = ax.application(process.pid)
        ax.wait_for(lambda: app.read("AXWindows"), "4D opened no window", timeout=90)
        time.sleep(1)
        app.set_boolean("AXFrontmost", True)
        time.sleep(1)
        wait_for_start(process, project, lambda: load("state.json"), BUILD, timeout=90, awake=False, area_list_demo=True, area_list_title=base.demo_title())
        window = next(w for w in app.read("AXWindows") if w.read("AXTitle") == base.TITLE)
        before = do()["vendor"]
        cards = do(area="Cards")["vendor"]
        began = time.monotonic()
        wake(process)
        table = ax.wait_for(lambda: window.find("/Lines"), "The array list was not published", timeout=60)
        results["timings"]["published"] = round(time.monotonic() - began, 2)
        check(ax.wait_for(lambda: table.count("AXRows"), "No rows", timeout=30) == rows, "every row of the array list is counted")
        check(process_mode := load("state.json")["compiled"] is compiled, "4D runs in the intended mode", process_mode)

        def value(cell):
            """The cell's value as a client reads it; None for a cell that says it was not read."""
            ax.wait_for(lambda: cell.read("AXHelp") != "Loading cell value", "A cell did not load", timeout=30)
            content = cell.read("AXChildren")[0]
            if content.read("AXRole") == "AXCheckBox":
                return f"box {int(content.read('AXValue'))}"
            return cell.read("AXValue")

        def expected(state, row, column, text):
            number = column["number"]
            if number == HIDDEN:
                return ""
            if number == SHIP:
                return f"box {int(row % 3 == 0)}" if state.get("plain", True) else None
            if number == STATE:
                return f"box {row % 3}" if state.get("plain", True) else None
            return text.replace("<b>", "").replace("</b>", "")

        def compare(message, *formulas, gone=(), plain=True, boxes=None):
            """Published rows and columns against AreaList's, after these changes."""
            if formulas:
                do(*formulas)
                time.sleep(0.6)  # AreaList draws the change, and fetches what it shows, after this event.
            state = do()["vendor"]
            state["plain"] = plain
            wanted = [f"column.{k['number']}" for k in state["columns"]]
            places = {item["row"]: item["row"] - sum(g < item["row"] for g in gone) for item in state["shown"]}

            def matches():
                current = window.find("/Lines")
                identifiers = [k.read("AXIdentifier").rsplit("/", 1)[1] for k in current.read("AXColumns") or []]
                shown = [r.read("AXIndex") + 1 for r in current.read("AXVisibleRows") or []]
                return current if identifiers == wanted and shown == list(places.values()) else None

            current = None
            try:
                current = ax.wait_for(matches, "", timeout=15)
            except AssertionError:
                found = window.find("/Lines")
                check(False, message, [wanted, list(places.values()), [k.read("AXIdentifier") for k in found.read("AXColumns") or []],
                                       [r.read("AXIndex") + 1 for r in found.read("AXVisibleRows") or []]])
                return state, found, places
            titles = [k.read("AXHeader").read("AXTitle") or k.read("AXHeader").read("AXDescription") for k in current.read("AXColumns")]
            wrong = [] if titles == [k["title"] for k in state["columns"]] else [titles]
            wrong += [] if current.count("AXRows") == state["rows"] - len(gone) else [current.count("AXRows")]
            for item in state["shown"]:
                for index, column in enumerate(state["columns"]):
                    want = expected(state, item["row"], column, item["values"][index])
                    if want is None:
                        want = f"box {boxes(item, column)}"
                    cell = current.cell(index, places[item["row"]] - 1)
                    deadline = time.monotonic() + 10
                    while (got := value(cell)) != want and time.monotonic() < deadline:
                        time.sleep(0.1)
                    name = f"/cell/{places[item['row']]}/column.{column['number']}"
                    if got != want or not cell.read("AXIdentifier").endswith(name):
                        wrong.append([name, want, got])
            check(not wrong, message, wrong[:5])
            return state, current, places

        def under_pointer(message, state, current, places, picks):
            """AreaList's own row and column under a pointer put on the middle of a published cell."""
            wrong = []
            for row_index, column_index in picks:
                item, column = state["shown"][row_index], state["columns"][column_index]
                cell = current.cell(column_index, places[item["row"]] - 1)
                (x, y), (w, h) = cell.read("AXPosition"), cell.read("AXSize")
                move_pointer(x + w / 2, y + h / 2)
                time.sleep(0.3)
                over = do("Form.reply.row:=AL_GetAreaLongProperty(Form.area; ALP_Area_RollOverRow)", "Form.reply.column:=AL_GetAreaLongProperty(Form.area; ALP_Area_RollOverCol)")
                if (over["row"], over["column"]) != (item["row"], column["number"]):
                    wrong.append([item["row"], column["number"], over["row"], over["column"], (x, y, w, h)])
            check(not wrong, message, wrong)

        state, table, places = compare("the first screen matches AreaList: rows, columns, titles, values, checkboxes")
        under_pointer("cells lie where AreaList finds them under the pointer", state, table, places, [(0, 0), (1, 3), (4, 5), (3, 2)])
        focus = app.read("AXFocusedUIElement")
        after = do()["vendor"]
        check(all(after[k] == before[k] for k in ("scrollTop", "scrollLeft", "selected", "record", "loaded", "calculated")),
              "reading the screen scrolls, selects, loads and calculates nothing", [before["calculated"], after["calculated"]])

        # Off screen: the last row, read without moving the list.
        last = table.cell(1, rows - 1)
        check(value(last) == "Item 000001" and last.read("AXIdentifier").endswith(f"/cell/{rows}/column.2"), "a row far off screen is read", value(last))
        far = table.cell(8, rows - 1)
        value(far)
        after = do()["vendor"]
        check(after["scrollTop"] == 0 and after["calculated"] == before["calculated"], "reading off screen neither scrolls nor calculates", after["calculated"])

        state, table, places = compare("scrolled down and sideways by columns", "AL_SetAreaRealProperty(Form.area; ALP_Area_ScrollTop; 1000)", "AL_SetAreaRealProperty(Form.area; ALP_Area_ScrollLeft; 2)")
        under_pointer("scrolled cells lie where AreaList finds them", state, table, places, [(2, 3), (5, 6)])
        check(do("Form.reply.by:=AL_GetAreaLongProperty(Form.area; ALP_Area_ScrollColumns)")["by"] == 1, "that list scrolls by columns")
        compare("scrolled to the end", f"AL_SetRowLongProperty(Form.area; {rows}; ALP_Row_Reveal; 0; 1)")
        state, table, places = compare("scrolled back, the first two columns locked", "AL_SetAreaRealProperty(Form.area; ALP_Area_ScrollTop; 0)", "AL_SetAreaLongProperty(Form.area; ALP_Area_ColsLocked; 2)", "AL_SetAreaRealProperty(Form.area; ALP_Area_ScrollLeft; 2)")
        under_pointer("locked and scrolled cells lie where AreaList finds them", state, table, places, [(0, 1), (2, 5), (3, 6)])
        state, table, places = compare("scrolled sideways by points", "AL_SetAreaLongProperty(Form.area; ALP_Area_ColsLocked; 1)", "AL_SetAreaLongProperty(Form.area; ALP_Area_ScrollColumns; 0)", "AL_SetAreaRealProperty(Form.area; ALP_Area_ScrollLeft; 130)")
        under_pointer("cells scrolled by points lie where AreaList finds them", state, table, places, [(0, 0), (2, 5), (3, 6)])
        state, table, places = compare("columns moved and one hidden", "AL_SetAreaLongProperty(Form.area; ALP_Area_ColsLocked; 0)", "AL_SetAreaRealProperty(Form.area; ALP_Area_ScrollLeft; 0)",
                                       "AL_SetAreaLongProperty(Form.area; ALP_Area_ScrollColumns; 1)", "AL_SetColumnLongProperty(Form.area; 2; ALP_Column_Visible; 0)", 'SetGrid("[3,1,10,5,6,7,8,9,4]")')
        check([k["number"] for k in state["columns"]] == [3, 1, 10, 5, 6, 7, 8, 9, 4], "AreaList moved and hid those columns", state["columns"])
        under_pointer("moved columns lie where AreaList finds them", state, table, places, [(1, 0), (2, 2), (0, 4)])
        compare("columns restored", "AL_SetColumnLongProperty(Form.area; 2; ALP_Column_Visible; 1)", 'SetGrid("[1,2,3,4,5,6,7,8,9,10]")')

        state, table, places = compare("three rows hidden", 'HideRows(True)', gone=(2, 5, 6))
        check([i["row"] for i in state["shown"]][:4] == [1, 3, 4, 7], "AreaList hid those rows", [i["row"] for i in state["shown"]])
        under_pointer("rows after hidden ones lie where AreaList finds them", state, table, places, [(1, 1), (3, 0)])
        check(value(table.cell(0, rows - 4)) == f"C{rows:06d}", "the last row keeps its value after hidden ones", value(table.cell(0, rows - 4)))
        compare("rows shown again", 'HideRows(False)')

        # A sort moves other rows under the same places.
        rank = lambda item, column: (int(item["values"][0][1:]) % 3 == 0) if column["number"] == SHIP else int(item["values"][0][1:]) % 3
        state, table, places = compare("sorted by Item", "AL_SetAreaLongProperty(Form.area; ALP_Area_SortList; 2)", plain=False, boxes=lambda i, k: int(rank(i, k)))
        check(state["shown"][0]["values"][1] == "Item 000001", "AreaList sorted the rows", state["shown"][0])
        check(value(table.cell(1, rows - 1)) == f"Item {rows:06d}", "a row read before the sort is read again", value(table.cell(1, rows - 1)))
        compare("sorted back by Code", "AL_SetAreaLongProperty(Form.area; ALP_Area_SortList; 1)")

        state, table, places = compare("a row selected", "AL_SetAreaLongProperty(Form.area; ALP_Area_SelRow; 4)")
        ax.wait_for(lambda: [r.read("AXIndex") for r in table.read("AXSelectedRows") or []] == [3], "The selection was not published", timeout=10)
        check(state["selected"] == [4], "the selected row is AreaList's")

        do('GOTO OBJECT(*; "Lines")')
        ax.wait_for(lambda: do('Form.reply.focus:=OBJECT Get name(Object with focus)')["focus"] == "Lines", "The list did not take the focus", timeout=10)
        do(f'AL_SetAreaTextProperty(Form.area; ALP_Area_EntryGotoCell; "3,{NOTE}")')
        state = ax.wait_for(lambda: (s := do()["vendor"])["row"] == 3 and s, "The editor did not open", timeout=10)

        def opened():
            focused = app.read("AXFocusedUIElement")
            return focused if focused and f"/cell/3/column.{NOTE}/" in (focused.read("AXIdentifier") or "") else None

        editor = ax.wait_for(opened, "The open cell does not have the focus", timeout=15)
        check(editor.read("AXValue") == state["text"] == "Note 3" and editor.read("AXDescription") == "Note", "the open editor is its cell, with AreaList's text", editor.read("AXValue"))
        do('AL_SetAreaTextProperty(Form.area; ALP_Area_EntryText; "Changed")')
        ax.wait_for(lambda: opened() and opened().read("AXValue") == "Changed", "The edited text was not published", timeout=10)
        check(value(table.cell(NOTE - 1, 3)) == "Note 4", "its neighbours keep their own values")
        do('GOTO OBJECT(*; "Note")')

        # Rows of different heights, first and further down, then a layout whose cells the bridge cannot tell apart surely.
        state, table, places = compare("rows of different heights", "AL_SetAreaRealProperty(Form.area; ALP_Area_ScrollLeft; 0)", "AL_SetAreaLongProperty(Form.area; ALP_Area_NumRowLines; 0)", "AL_SetColumnLongProperty(Form.area; 1; ALP_Column_CalcHeight; 1)", "AL_SetRowRealProperty(Form.area; 2; ALP_Row_Size; 26)",
                                       "AL_SetRowRealProperty(Form.area; 5; ALP_Row_Size; 20)", "AL_SetAreaLongProperty(Form.area; ALP_Area_UpdateData; 0)")
        heights = {table.cell(0, places[i["row"]] - 1).read("AXSize")[1] for i in state["shown"][:5]}
        check(len(heights) > 1, "AreaList drew those rows at different heights", list(heights))
        under_pointer("cells of rows of different heights lie where AreaList finds them", state, table, places, [(1, 1), (2, 0), (3, 3)])
        state, table, places = compare("scrolled past rows of different heights", f"AL_SetRowRealProperty(Form.area; {rows // 2 + 1}; ALP_Row_Size; 26)",
                                       "AL_SetAreaLongProperty(Form.area; ALP_Area_UpdateData; 0)", f"AL_SetRowLongProperty(Form.area; {rows // 2}; ALP_Row_ScrollTo; 0)")
        under_pointer("those lie where AreaList finds them too", state, table, places, [(1, 1), (2, 0), (3, 3)])
        do("AL_SetAreaLongProperty(Form.area; ALP_Area_Transposed; 1)", area=None)
        whole = ax.wait_for(lambda: (t := window.find("/Lines")) and not t.count("AXRows") and t, "A transposed list kept its rows", timeout=15)
        check(whole.read("AXRole") == "AXTable" and not whole.read("AXChildren"), "a transposed list is named as one table, with no guessed cells")
        do("AL_SetAreaLongProperty(Form.area; ALP_Area_Transposed; 0)", area=None)

        # The list of fields: rows on screen from AreaList's cache, others not read.
        cards_table = window.find("/Cards")
        check(cards["rows"] == 80 and cards_table is not None and cards_table.count("AXRows") == 80, "the list of fields counts its records", cards["rows"])
        first = do(area="Cards")["vendor"]
        wrong = []
        for item in first["shown"][:4]:
            want = [item["values"][0], item["values"][1], f"box {int(item['row'] % 2 == 0)}"]
            got = [value(cards_table.cell(k, item["row"] - 1)) for k in range(3)]
            wrong += [] if got == want else [[want, got]]
        check(not wrong, "its rows on screen match AreaList", wrong)
        hidden = cards_table.cell(1, 60)
        ax.wait_for(lambda: hidden.read("AXHelp") != "Loading cell value", "An unread cell did not say so", timeout=15)
        after = do(area="Cards")["vendor"]
        check(hidden.read("AXValue") is None and hidden.read("AXHelp") == "Not read: this row is not on screen", "a record off screen says that it is not read", hidden.read("AXHelp"))
        check((after["record"], after["loaded"]) == (cards["record"], cards["loaded"]), "reading it loads no record", [cards["record"], after["record"], cards["loaded"], after["loaded"]])
        do("AL_SetRowLongProperty(Form.cards; 61; ALP_Row_Reveal; 0; 1)", area="Cards")
        ax.wait_for(lambda: hidden.read("AXValue") == "Card 020", "A record scrolled into view was not read", timeout=15)
        check(True, "a record scrolled into view is read")

        part = window.find("/Child/Parts")
        check(part is not None and part.count("AXRows") == 5 and value(part.cell(0, 4)) == "Part 5", "a list in a subform has its cells")
        check(not (resources / "error.json").exists(), "the fixture reports no error", load("error.json"))
        results["focusAtStart"] = focus.read("AXIdentifier") if focus else None
    except (AssertionError, RuntimeError) as error:
        check(False, "the run finished", f"{error} {load('error.json')} {screens(process.pid)}")
    finally:
        if process.poll() is None:
            process.terminate()
            process.wait(timeout=30)
    return all(item["passed"] for item in results["checks"])


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--server", type=Path, required=True, help="4D Server.app, used to compile the fixture")
    parser.add_argument("--run", action="store_true")
    parser.add_argument("--area-list-plugin", type=Path, default=find_alp_plugin(), help="The vendor's ALP.bundle")
    parser.add_argument("--rows", type=int, nargs="+", default=[120, 3000])
    parser.add_argument("--mode", choices=("interpreted", "compiled"), action="append", help="default: both")
    parser.add_argument("--arch", choices=("arm64", "x86_64"), default="arm64")
    args = parser.parse_args()
    if not args.run or not ax.trusted() or not args.area_list_plugin:
        parser.error("--run, Accessibility permission and AreaList Pro are required")
    if subprocess.run(["pgrep", "-x", "4D"], capture_output=True).returncode == 0:
        parser.error("Close 4D before launching this owned fixture")
    report, passed = {}, True
    for rows in args.rows:
        project = base.prepare(args.server.expanduser().resolve(), args.area_list_plugin.expanduser().resolve(), BUILD / "AccessibilityBridge.bundle",
                               [BUILD / "AccessibilityBridge.4dbase", BUILD / "AccessibilityBridge_ALP.4dbase"], False, arrays=ARRAYS, startup=startup(rows), form=FORM,
                               objects=OBJECTS, catalog=catalog(), forms={"Child": {"width": 200, "height": 110, "method": "ChildForm", "events": ["onLoad"],
                               "pages": [None, {"objects": {"Parts": {**AREA, "left": 5, "top": 5, "width": 180, "height": 95}}}]}},
                               extra={"Vendor": VENDOR, "Calculate": CALCULATE, "HideRows": HIDE_ROWS, "SetGrid": SET_GRID, "ChildForm": SUBFORM,
                                      "Compiler_Cells": "C_LONGINT(calcRows)\nC_LONGINT(Calculate; $1; $2; $3; $5; $6)\nC_POINTER(Calculate; $4)\nC_LONGINT(Vendor; $1)\nC_OBJECT(Vendor; $0)\nC_BOOLEAN(HideRows; $1)\nC_TEXT(SetGrid; $1)\n"})
        for mode in args.mode or ("interpreted", "compiled"):
            passed = run(project, mode == "compiled", rows, args.arch, report) and passed
    (BUILD / "alp-cells-report.json").write_text(json.dumps(report, indent=2) + "\n")
    print("PASS" if passed else "FAIL", json.dumps({k: f"{sum(i['passed'] for i in v['checks'])}/{len(v['checks'])}" for k, v in report.items()}))
    raise SystemExit(0 if passed else 1)


if __name__ == "__main__":
    main()
