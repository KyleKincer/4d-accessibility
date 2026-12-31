#!/usr/bin/env python3
"""Check that waking the bridge raises no 4D error whatever an AreaList Pro area shows.

Each case opens a form with no bridge code and one kind of source: database fields, fields beside a
calculated column, an entity selection, a collection, arrays the adapter cannot read, or no column.
The first four run with a few records and with 2,500, over the 2,000 rows areas were once limited to.
A client then reads the window. 4D must show no error, the area must be published, and an ordinary
field must still answer. --kit runs a released kit's plugin and components instead of build/.

    python3 test_alp_sources.py --server "/Applications/4D/4D Server.app" --run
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

SOURCES = {
    "fields": "$error:=AL_AddColumn(Form.area; ->[Card]number)\n  $error:=AL_AddColumn(Form.area; ->[Card]name)\n  $error:=AL_AddColumn(Form.area; ->[Card]paid)",
    "fields and calculated": "$error:=AL_AddColumn(Form.area; ->[Card]name)\n  $error:=AL_AddCalculatedColumn(Form.area; Is text; \"Calculate\")",
    "entities": "Form.data:=ds.Card.all()\n  sourceObject:=Form.data\n  $error:=AL_SetAreaPtrProperty(Form.area; ALP_Area_EntitySelection; ->sourceObject)\n  $error:=AL_AddEntityColumn(Form.area; \"name\"; Is text)",
    "collection": "sourceCollection:=ds.Card.all().toCollection(\"name\")\n  $error:=AL_SetAreaPtrProperty(Form.area; ALP_Area_Collection; ->sourceCollection)\n  $error:=AL_AddEntityColumn(Form.area; \"name\"; Is text)",
    "other arrays": "$error:=AL_AddColumn(Form.area; ->aText)\n  $error:=AL_AddColumn(Form.area; ->aPicture)\n  $error:=AL_AddColumn(Form.area; ->aObject)\n  $error:=AL_AddColumn(Form.area; ->aPointer)\n  $error:=AL_AddColumn(Form.area; ->aBlob)",
    "no column": "$error:=0",
}
ARRAYS = {"aText": "TEXT", "aPicture": "PICTURE", "aObject": "OBJECT", "aPointer": "POINTER", "aBlob": "BLOB"}
RECORDS = {"fields": (5, 2500), "fields and calculated": (5, 2500), "entities": (5, 2500), "collection": (5, 2500)}
STARTUP = "var $i; $window : Integer\n" + "".join(f"ARRAY {k}({n}; 3)\n" for n, k in ARRAYS.items()) + """aText{1}:="First"
TRUNCATE TABLE([Card])
For ($i; 1; //COUNT)
 CREATE RECORD([Card])
 [Card]number:=$i
 [Card]name:="Card "+String($i)
 SAVE RECORD([Card])
End for
ALL RECORDS([Card])
$window:=Open form window("Hidden"; Plain form window)
DIALOG("Hidden"; New object("note"; "Ordinary note"))
QUIT 4D
"""
FORM = """var $error : Integer
var $area : Pointer
If (Form event code=On Load)
 $area:=OBJECT Get pointer(Object named; "Lines")
 Form.area:=$area->
 //SOURCE
 SET TIMER(30)
Else
 File("/RESOURCES/state.json").setText(JSON Stringify(New object("compiled"; Is compiled mode; "rows"; AL_GetAreaLongProperty(Form.area; ALP_Area_Rows); "columns"; AL_GetAreaLongProperty(Form.area; ALP_Area_Columns); "at"; Milliseconds)))
End if
"""


def catalog():
    table, fields = uuid.uuid4().hex.upper(), [("number", 4), ("name", 10), ("paid", 1)]
    ids = {name: uuid.uuid4().hex.upper() for name, _ in fields}
    body = "".join(f'<field name="{name}" uuid="{ids[name]}" type="{kind}" id="{i}"'
                   + (' unique="true" never_null="true"' if name == "number" else ' limiting_length="80" never_null="true"' if name == "name" else ' never_null="true"')
                   + "/>" for i, (name, kind) in enumerate(fields, 1))
    return ('<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE base SYSTEM "http://www.4d.com/dtd/2007/base.dtd">\n'
            f'<base name="HiddenText" uuid="{uuid.uuid4().hex.upper()}" collation_locale="en"><schema name="DEFAULT_SCHEMA"/>'
            f'<table name="Card" uuid="{table}" id="1">{body}<primary_key field_name="number" field_uuid="{ids["number"]}"/></table></base>\n')


def outside_lists(window, suffix):
    """Find an element without reading the rows of a long list, which find() refuses."""
    pending = [window]
    while pending:
        element = pending.pop()
        if (element.read("AXIdentifier") or "").endswith(suffix):
            return element
        if element.read("AXRole") != "AXTable":
            pending.extend(e for e in element.read("AXChildren") or [] if isinstance(e, ax.Element))
    return None


def run(project, compiled, kind, records):
    resources = base.FIXTURE / "Resources"
    (resources / "state.json").unlink(missing_ok=True)
    data = base.FIXTURE / "synthetic.4dd"
    process = base.launch(project, compiled, data=("--data", str(data), *([] if data.exists() else ["--create-data"])))
    label, failures = f"{kind}, {'compiled' if compiled else 'interpreted'}", []

    def state():
        try:
            return json.loads((resources / "state.json").read_text(encoding="utf-8-sig"))
        except (OSError, ValueError):
            return {}

    try:
        app = ax.application(process.pid)
        ax.wait_for(lambda: app.read("AXWindows"), "4D opened no window", timeout=90)
        time.sleep(1)
        app.set_boolean("AXFrontmost", True)
        time.sleep(1)
        wait_for_start(process, project, state, BUILD, timeout=60, awake=False, area_list_demo=True, area_list_title=base.demo_title())
        shown = state()
        failures += [] if kind not in RECORDS or shown.get("rows") == records else [f"AreaList shows {shown.get('rows')} rows, not {records}"]
        window = next(w for w in app.read("AXWindows") if w.read("AXTitle") == base.TITLE)
        wake(process)
        time.sleep(6)
        extra = [t for w in app.read("AXWindows") or [] if (t := w.read("AXTitle")) not in (base.TITLE, "Application")]
        failures += [f"4D opened {extra}"] if extra else []
        area, note = window.find("/Lines"), outside_lists(window, "/Note")
        failures += [] if area and area.read("AXRole") == "AXTable" else ["the area is not published"]
        failures += [] if note and note.read("AXValue") == "Ordinary note" else ["the ordinary field is not published"]
        before = state().get("at")
        time.sleep(1.5)
        failures += [] if state().get("at") != before else ["the form's timer stopped"]
        shown["published"] = area.count("AXRows") if area else None
    except (AssertionError, RuntimeError) as error:
        shown, failures = state(), failures + [str(error)]
    finally:
        if process.poll() is None:
            process.terminate()
            process.wait(timeout=30)
    print(f"{'FAIL' if failures else 'PASS'}: {label}: {shown.get('rows')} rows, {shown.get('columns')} columns, {shown.get('published')} published {failures or ''}", flush=True)
    return not failures


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--server", type=Path, required=True)
    parser.add_argument("--run", action="store_true")
    parser.add_argument("--area-list-plugin", type=Path, default=find_alp_plugin())
    parser.add_argument("--kind", choices=SOURCES, action="append", help="default: all")
    parser.add_argument("--mode", choices=("interpreted", "compiled"), action="append", help="default: both")
    parser.add_argument("--kit", type=Path)
    args = parser.parse_args()
    if not args.run or not ax.trusted() or not args.area_list_plugin:
        parser.error("--run, Accessibility permission and AreaList Pro are required")
    if subprocess.run(["pgrep", "-x", "4D"], capture_output=True).returncode == 0:
        parser.error("Close 4D before launching this owned fixture")
    package = lambda name: next(args.kit.rglob(name)) if args.kit else BUILD / name
    passed = True
    for kind, records in ((kind, n) for kind in args.kind or SOURCES for n in RECORDS.get(kind, (5,))):
        project = base.prepare(args.server.resolve(), args.area_list_plugin.resolve(), package("AccessibilityBridge.bundle"),
                               [package("AccessibilityBridge.4dbase"), package("AccessibilityBridge_ALP.4dbase")], False, arrays=ARRAYS, startup=STARTUP.replace("//COUNT", str(records)),
                               form=FORM.replace("//SOURCE", SOURCES[kind]), catalog=catalog(),
                               extra={"Compiler_Sources": "C_OBJECT(sourceObject)\nC_COLLECTION(sourceCollection)\nC_LONGINT(Calculate; $1; $2; $3; $5; $6)\nC_POINTER(Calculate; $4)\n", "Calculate": "#DECLARE($a : Integer; $c : Integer; $k : Integer; $p : Pointer; $f : Integer; $n : Integer)\n"})
        for mode in args.mode or ("interpreted", "compiled"):
            passed = run(project, mode == "compiled", kind, records) and passed
    raise SystemExit(0 if passed else 1)


if __name__ == "__main__":
    main()
