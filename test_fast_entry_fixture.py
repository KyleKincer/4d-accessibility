#!/usr/bin/env python3
"""Check that an accessibility client is told of text entered faster than the bridge's timed checks.

A form holds the list boxes and list subform 4D offers, and ordinary fields. The test types into each at
the speed of a barcode scanner, ending with Return or Tab, while a client observes the dormant bridge. For
each entry the client must learn the whole value of the very cell it was typed in, before it hears that the
focus went on. No other cell may ever be given that value. What 4D stored decides what is right.
"""
import argparse
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
import uuid
from collections import Counter, defaultdict

from build_component import BUILD, PACKAGE, literal, project_at, run_utility, verify_package

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT / "tests"))
import mac_ax as ax
from fixture_desktop import wait_for_start
from test_first_click_fixture import click

FIXTURE = BUILD / "fast-entry-fixture"
APPLICATION = "/Applications/4D/4D.app/Contents/MacOS/4D"
PLUGIN = BUILD / "AccessibilityBridge.bundle"
TITLE = "AXB fast entry"
RETURN, TAB = 36, 48
ROWS, SHOWN, COLUMNS = 40, 6, 4
LISTS = {"Lines": (20, 20), "Arrays": (520, 20), "Records": (20, 210), "Items": (520, 210)}
WIDTH, PITCH, HEADER = 110, 20, 22


def secret(place):
    """With --passwords, columns 2 and 4 and every other field hide what is typed."""
    return place[-1] % 2 == (1 if place[0] == "Field" else 0)


def prepare(server, compiled, passwords=False, slow=0):
    if FIXTURE.exists():
        FIXTURE.rename(BUILD / ("fast-entry-previous-" + uuid.uuid4().hex))
    project = project_at(FIXTURE, "FastEntry")
    sources = FIXTURE / "Project/Sources"
    methods = sources / "Methods"
    shutil.copytree(PACKAGE, FIXTURE / "Components/AccessibilityBridge.4dbase")
    (FIXTURE / "Plugins").mkdir()
    shutil.copytree(PLUGIN, FIXTURE / "Plugins/AccessibilityBridge.bundle")
    # Two tables, so that the list box and the list subform each have a selection.
    tables = indexes = ""
    for number, name in ((1, "Record"), (2, "Item")):
        table, key = uuid.uuid4().hex.upper(), uuid.uuid4().hex.upper()
        fields = f'<field name="id" uuid="{key}" type="4" id="1" unique="true" never_null="true"/>' + "".join(
            f'<field name="c{c}" uuid="{uuid.uuid4().hex.upper()}" type="10" id="{c + 1}"/>' for c in range(1, COLUMNS + 1))
        tables += f'<table name="{name}" uuid="{table}" id="{number}">{fields}<primary_key field_name="id" field_uuid="{key}"/></table>'
        indexes += (f'<index kind="regular" unique_keys="true" name="{name}Key" uuid="{uuid.uuid4().hex.upper()}" type="7"><field_ref uuid="{key}" name="id">'
                    f'<table_ref uuid="{table}" name="{name}"/></field_ref></index>')
    (sources / "catalog.4DCatalog").write_text(
        '<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE base SYSTEM "http://www.4d.com/dtd/2007/base.dtd">\n'
        f'<base name="FastEntry" uuid="{uuid.uuid4().hex.upper()}" collation_locale="en"><schema name="DEFAULT_SCHEMA"/>{tables}{indexes}</base>\n')
    (sources / "DatabaseMethods").mkdir()
    arrays = "\n".join(f"ARRAY TEXT(entry{c}; {ROWS})" for c in range(1, COLUMNS + 1))
    (sources / "DatabaseMethods/onStartup.4dm").write_text(f'''ON ERR CALL("EntryError")
var $i; $c; $window : Integer
var $data; $entity : Object
var $store : Text
{arrays}
$data:=New object("lines"; New collection)
For ($i; 0; 19)
 $data["f"+String($i)]:=""
End for
For ($i; 1; {ROWS})
 $data.lines.push(New object("c1"; ""; "c2"; ""; "c3"; ""; "c4"; ""))
 For each ($store; New collection("Record"; "Item"))
  $entity:=ds[$store].new()
  $entity.id:=$i
  $entity.save()
 End for each
End for
ALL RECORDS([Record])
ORDER BY([Record]; [Record]id; >)
ALL RECORDS([Item])
ORDER BY([Item]; [Item]id; >)
READ WRITE([Record])
READ WRITE([Item])
$window:=Open form window("Entry"; Plain form window; 20; 60)
DIALOG("Entry"; $data)
CLOSE WINDOW($window)
QUIT 4D
''')
    (methods / "EntryError.4dm").write_text('File("/RESOURCES/error.json").setText(JSON Stringify(New object("error"; Error; "method"; Error method; "line"; Error line)))\nQUIT 4D\nABORT\n')
    (methods / "EntryForm.4dm").write_text('If (Form event code=On Load)\n File("/RESOURCES/ready.json").setText("{}")\nEnd if\n')
    (methods / "Compiler_Entry.4dm").write_text("\n".join(f"ARRAY TEXT(entry{c}; 0)" for c in range(1, COLUMNS + 1)) + "\n")
    held = "\n".join(f' $row["c{c}"]:=entry{c}{{$i}}' for c in range(1, COLUMNS + 1))
    (methods / "EntryDone.4dm").write_text(f'''var $i : Integer
var $row; $all : Object
UNLOAD RECORD([Record])
UNLOAD RECORD([Item])
$all:=OB Copy(Form)
$all.Lines:=$all.lines
$all.Arrays:=New collection
For ($i; 1; {ROWS})
 $row:=New object
{held}
 $all.Arrays.push($row)
End for
$all.Records:=ds.Record.all().orderBy("id").toCollection()
$all.Items:=ds.Item.all().orderBy("id").toCollection()
File("/RESOURCES/stored.json").setText(JSON Stringify($all))
CANCEL
''')

    def listbox(name, at, kind, source, columns):
        definition = {"type": "listbox", "listboxType": kind, "left": at[0], "top": at[1], "width": WIDTH * COLUMNS + 20, "height": HEADER + PITCH * SHOWN + 6,
                      "rowHeight": f"{PITCH}px", "headerHeight": f"{HEADER}px", "scrollbarVertical": "hidden", "scrollbarHorizontal": "hidden",
                      "columns": [{"name": f"{name}{c}", "header": {"name": f"{name}Header{c}", "text": f"Entry {c}"}, "footer": {"name": f"{name}Footer{c}"},
                                   "width": WIDTH, "dataSource": columns(c), "dataSourceTypeHint": "text", "enterable": True} for c in range(1, COLUMNS + 1)]}
        definition.update(source)
        return definition

    # Nothing but 4D's password font tells them apart. It comes from the definition, or from code as the form opens.
    hidden = {"fontFamily": "%password"} if passwords else {}
    objects = {
        "Lines": listbox("Lines", LISTS["Lines"], "collection", {"dataSource": "Form.lines"}, lambda c: f"This.c{c}"),
        "Arrays": listbox("Arrays", LISTS["Arrays"], "array", {}, lambda c: f"entry{c}"),
        "Records": listbox("Records", LISTS["Records"], "currentSelection", {"table": 1}, lambda c: f"[Record]c{c}"),
        "Items": {"type": "subform", "left": LISTS["Items"][0], "top": LISTS["Items"][1], "width": WIDTH * COLUMNS + 20, "height": HEADER + PITCH * SHOWN + 6,
                  "table": 2, "listForm": "Rows", "selectionMode": "multiple", "enterableInList": True, "borderStyle": "solid", "scrollbarVertical": "visible"},
        "Done": {"type": "button", "text": "Done", "left": 20, "top": 510, "width": 100, "height": 24, "method": "EntryDone", "events": ["onClick"]}}
    for i in range(20):
        left, top = field_at(i)
        objects[f"Name{i}"] = {"type": "text", "text": f"Entry {i}", "left": left, "top": top, "width": 60, "height": 18}
        objects[f"Field{i}"] = {"type": "input", "left": left + 64, "top": top, "width": 150, "height": 18, "dataSource": f"Form.f{i}"}
    if passwords:
        for name in ("Lines", "Arrays", "Records"):
            objects[name]["columns"][1].update(hidden)
        for i in range(1, 20, 4):
            objects[f"Field{i}"].update(hidden)
        late = [f"{name}4" for name in ("Lines", "Arrays", "Records")] + [f"Field{i}" for i in range(3, 20, 4)]
        (methods / "EntryForm.4dm").write_text("If (Form event code=On Load)\n" + "".join(f' OBJECT SET FONT(*; "{name}"; "%password")\n' for name in late)
                                               + ' File("/RESOURCES/ready.json").setText("{}")\nEnd if\n')
    slowly = {"method": "EntrySlow", "events": ["onDataChange"]} if slow else {}
    if slow:
        (methods / "EntrySlow.4dm").write_text(f"var $end : Integer\n$end:=Milliseconds+{slow}\nWhile (Milliseconds<$end)\nEnd while\n")
        for name in ("Lines", "Arrays", "Records"):
            objects[name]["events"] = ["onDataChange"]
            for column in objects[name]["columns"]:
                column.update(slowly)
        for i in range(20):
            objects[f"Field{i}"].update(slowly)
    form = sources / "Forms/Entry"
    form.mkdir(parents=True)
    (form / "form.4DForm").write_text(json.dumps({"windowTitle": TITLE, "width": 1000, "height": 545, "method": "EntryForm", "events": ["onLoad", "onDataChange"],
                                                 "pages": [None, {"objects": objects}]}, indent=2) + "\n")
    rows = sources / "TableForms/2/Rows"
    rows.mkdir(parents=True)
    body = {}
    for c in range(1, COLUMNS + 1):
        left = (c - 1) * WIDTH
        body[f"Title{c}"] = {"type": "text", "text": f"Entry {c}", "left": left, "top": 2, "width": WIDTH - 4, "height": 16}
        body[f"Item{c}"] = {"type": "input", "left": left, "top": HEADER, "width": WIDTH - 4, "height": PITCH, "dataSource": f"[Item]c{c}",
                            "dataSourceTypeHint": "text", "borderStyle": "none", **(hidden if c % 2 == 0 else {}), **slowly}
    end = HEADER + PITCH
    (rows / "form.4DForm").write_text(json.dumps({"destination": "listScreen", "width": WIDTH * COLUMNS, "height": end, "markerHeader": HEADER, "markerBody": end,
                                                 "markerBreak": end, "markerFooter": end, "pages": [None, {"objects": body}]}, indent=2) + "\n")
    if compiled:
        info = plistlib.loads((server / "Contents/Info.plist").read_bytes())
        with tempfile.TemporaryDirectory(prefix="fast-entry-compile-", dir=BUILD) as temporary:
            driver = Path(temporary)
            project_at(driver, "Driver")
            result = run_utility(server / "Contents/MacOS" / info["CFBundleExecutable"], driver,
                '$options:=New object("targets"; New collection("arm64_macOS_lib"; "x86_64_generic"); "typeInference"; "locals")\n'
                f'$options.plugins:=Folder({literal(FIXTURE / "Plugins")})\n'
                f'$options.components:=New collection(File({literal(FIXTURE / "Components/AccessibilityBridge.4dbase/AccessibilityBridge.4DZ")}))\n'
                f'$result:=Compile project(File({literal(project)}); $options)', 120)
        if not (result.get("success") is True and not [e for e in result.get("errors") or [] if e.get("isError")]):
            print(json.dumps(result, indent=2))
            raise SystemExit("FAIL: fast-entry fixture compilation")
    return project


def field_at(i):
    return 20 + 240 * (i // 5), 375 + (i % 5) * 26


class Entries:
    """The entries of one run: where each was typed, and what."""
    def __init__(self, client, origin, gap):
        self.client, self.origin, self.gap, self.made, self.serial = client, origin, gap, [], int(time.time()) % 900 + 100

    def click(self, x, y, times=1):
        for i in range(times):
            click(self.origin[0] + x, self.origin[1] + y)
            time.sleep(0.7)

    def open(self, place, row, column):
        left, top = LISTS[place]
        self.click(left + (column - 1) * WIDTH + 55, top + HEADER + (row - 1) * PITCH + 10, 2)

    def wheel(self, place, lines):
        left, top = LISTS[place]
        for _ in range(abs(lines)):
            subprocess.run([self.client, "wheel", str(self.origin[0] + left + 200), str(self.origin[1] + top + 80), str(-3 if lines < 0 else 3)], check=True)
            time.sleep(0.2)
        time.sleep(1)

    def scan(self, group, key, rest, count=1):
        """Enter one text, or several without a pause between them."""
        typed, arguments = [], []
        for _ in range(count):
            self.serial += 1
            typed.append(f"ZZ{len(self.made) + len(typed):03d}{self.serial}84720")
            arguments += [str(key), typed[-1]]
        took, sent, passed = map(float, subprocess.check_output([self.client, "type", str(self.gap), *arguments], text=True).split())
        for text in typed:
            self.made.append({"group": group, "text": text, "end": "Return" if key == RETURN else "Tab", "ms": took / count, "lost": int(sent - passed)})
        time.sleep(rest)


def named(line):
    """The place an element names: an ordinary field, or a list's row and column."""
    identifier = line.get("id", "")
    parts = identifier.split("/")
    if len(parts) > 2 and parts[2].startswith("Field"):
        return ("Field", int(parts[2][5:]))
    if "cell" in parts:
        at = parts.index("cell")
        return (parts[2], int(parts[at + 1]), int(parts[at + 2][-1]))
    if "visible" in parts and line.get("row"):
        return (parts[2], int(line["row"]), int(parts[-1][-1]))
    return identifier


def score(entries, stored, heard):
    """What the client learned of each entry, by where 4D stored it."""
    totals, wrong = defaultdict(Counter), []
    where = {}
    for name in LISTS:
        for r, row in enumerate(stored[name], 1):
            where.update({row[f"c{c}"]: (name, r, c) for c in range(1, COLUMNS + 1) if row.get(f"c{c}")})
    where.update({stored[f"f{i}"]: ("Field", i) for i in range(20) if stored[f"f{i}"]})
    for line in heard:
        value = line.get("value")
        if line.get("complete") and value in where and named(line) != where[value]:
            wrong.append(line)
    for entry in entries:
        total = totals[entry["group"], entry["end"]]
        total["entries"] += 1
        place = where.get(entry["text"])
        if entry["lost"]:
            total["keys lost before 4D"] += 1  # by macOS or the test's own client
            continue
        if not place:
            total["not stored as typed"] += 1
            continue
        lines = [line for line in heard if named(line) == place]
        whole = [line for line in lines if line.get("value") == entry["text"] and line.get("complete")]
        left = [line for line in lines if line["what"] == "left"]
        if not whole:
            total["value at some time" if any(line.get("value") == entry["text"] for line in lines) else "no value"] += 1
        elif left and min(line["at"] for line in whole) > left[-1]["at"]:
            total["whole, only after the focus moved"] += 1
        elif left and (left[-1].get("value") != entry["text"] or not left[-1].get("complete")):
            total["whole, then not when left"] += 1
        else:
            total["whole"] += 1
    return totals, wrong


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--server", required=True, type=Path)
    parser.add_argument("--intel", action="store_true")
    parser.add_argument("--interpreted", action="store_true")
    parser.add_argument("--gap", type=int, default=5, help="milliseconds between keys")
    parser.add_argument("--rest", type=float, default=0.5, help="seconds after each entry")
    parser.add_argument("--only", action="append", choices=[*LISTS, "Field"])
    parser.add_argument("--out", type=Path, default=BUILD / "fast-entry-report.json")
    parser.add_argument("--plugin", type=Path, help="another build of the plugin to test")
    parser.add_argument("--poll", action="store_true", help="have a second client read the focused element without a pause")
    parser.add_argument("--slow", type=int, default=0, help="milliseconds a method takes for each entry, as one that looks a value up")
    parser.add_argument("--passwords", action="store_true", help="hide half of the places with 4D's password font: nothing typed there may ever be read")
    parser.add_argument("--hold", action="store_true", help="leave the fixture open")
    args = parser.parse_args()
    if subprocess.run(["pgrep", "-x", "4D"], capture_output=True).returncode == 0:
        parser.error("Close 4D before running the fixture")
    if not ax.trusted():
        parser.error("Accessibility permission is required")
    verify_package(PACKAGE)
    client = BUILD / "FastEntryClient"
    subprocess.run(["xcrun", "clang", "-fobjc-arc", "-O2", "-Wall", "-Wextra", "-Werror", str(ROOT / "tests/FastEntryClient.m"), "-framework", "Cocoa", "-o", str(client)], check=True)
    global PLUGIN
    PLUGIN = args.plugin or PLUGIN
    project = prepare(args.server.expanduser().resolve(), not args.interpreted, args.passwords, args.slow)
    resources = FIXTURE / "Resources"
    environment = {name: value for name, value in os.environ.items() if name != "AXB_ACTIVATION"}
    log = (BUILD / "fast-entry.log").open("w")
    process = subprocess.Popen([*(["arch", "-x86_64"] if args.intel else []), APPLICATION, "--project", str(project), "--opening-mode",
                                "interpreted" if args.interpreted else "compiled", "--create-data", "--data", str(FIXTURE / "Data.4DD"), "--webadmin-auto-start", "false"],
                               stdout=log, stderr=log, env=environment)
    watch = poll = None
    try:
        wait_for_start(process, project, lambda: (resources / "ready.json").exists() or (resources / "error.json").exists(), BUILD, timeout=90, awake=False)
        assert not (resources / "error.json").exists(), (resources / "error.json").read_text()
        app = ax.application(process.pid)
        window = ax.wait_for(lambda: next((w for w in app.read("AXWindows") or [] if w.read("AXTitle") == TITLE), None), "The fixture's window is missing")
        x, y = window.read("AXPosition")
        origin = (x, y + window.read("AXSize")[1] - 545)
        heard_at = BUILD / "fast-entry-heard.jsonl"
        watch = subprocess.Popen([str(client), "watch", str(process.pid)], stdout=heard_at.open("w"))
        ax.wait_for(lambda: "ready" in heard_at.read_text(), "The client is not observing", timeout=20)
        if args.passwords or args.poll:
            polled_at = BUILD / "fast-entry-polled.jsonl"
            poll = subprocess.Popen([str(client), "poll", str(process.pid)], stdout=polled_at.open("w"))
        if args.hold:
            print("HOLD", process.pid, origin, flush=True)
            process.wait()
            return
        entries = Entries(str(client), origin, args.gap)
        for place in args.only or [*LISTS, "Field"]:
            if place == "Field":
                for i in range(20):
                    left, top = field_at(i)
                    entries.click(left + 100, top + 9)
                    entries.scan("Field", TAB if i % 2 else RETURN, args.rest)
                time.sleep(1.5)
                continue
            # Across the columns with Tab, then down the rows with Return.
            for row in range(1, 4):
                entries.open(place, row, 1)
                for column in range(1, COLUMNS + 1):
                    entries.scan(place + " across", TAB, args.rest)
            for column in range(1, COLUMNS + 1):
                for row in range(4, 7):
                    entries.open(place, row, column)
                    entries.scan(place + " down", RETURN, max(args.rest, 0.3))
            # In rows further down, and one entry right after another.
            entries.wheel(place, -5)
            entries.open(place, 2, 1)
            for column in range(1, COLUMNS + 1):
                entries.scan(place + " scrolled", TAB, args.rest)
            entries.open(place, 4, 1)
            entries.scan(place + " at once", TAB, 1, 2 * COLUMNS)
            time.sleep(1)
        entries.click(70, 522)
        ax.wait_for(lambda: (resources / "stored.json").exists(), "4D did not say what it stored", timeout=10)
        time.sleep(0.5)
        stored = json.loads((resources / "stored.json").read_text("utf-8-sig"))
        heard = [json.loads(line) for line in heard_at.read_text().splitlines()][1:]
        totals, wrong = score(entries.made, stored, heard)
        if args.passwords:
            polled = [json.loads(line) for line in polled_at.read_text().splitlines()]
            places = {}
            for name in LISTS:
                for row, held in enumerate(stored[name], 1):
                    places.update({held[f"c{c}"]: (name, row, c) for c in range(1, COLUMNS + 1) if held.get(f"c{c}")})
            places.update({stored[f"f{i}"]: ("Field", i) for i in range(20) if stored[f"f{i}"]})
            typed = [e["text"] for e in entries.made if e["text"] in places]
            hidden = [text for text in typed if secret(places[text])]
            # Any piece that only a hidden text has: each has a number of its own.
            leaks = [line for line in heard + polled if any(text[:5] in str(line.get("value", "")) for text in hidden)]
            columns = lambda identifier: identifier.rsplit("/", 1)[-1]
            spoken = [line for line in heard + polled if line.get("value") and re.fullmatch(r"(Lines|Arrays|Records|Item)[24]|Field\d*[13579]", columns(line["id"]))]
            open_ones = [text for text in typed if text not in hidden]
            given = sum(any(line.get("value") == text for line in heard) for text in open_ones)
            print(f"{len(hidden)} hidden texts typed; answers that held any of one: {len(leaks)}; hidden places that gave any text: {len(spoken)}; polled values: {len(polled)}")
            print(f"{given} of {len(open_ones)} texts in the places beside them given")
            for line in (leaks + spoken)[:8]:
                print("  LEAK", line)
            args.out.write_text(json.dumps({"entries": entries.made, "stored": stored, "heard": heard, "polled": polled}, indent=1) + "\n")
            passed = hidden and polled and not leaks and not spoken and given == len(open_ones)
            print("PASS" if passed else "FAIL")
            sys.exit(0 if passed else 1)
        args.out.write_text(json.dumps({"entries": entries.made, "stored": stored, "heard": heard}, indent=1) + "\n")
        print(f"{'x86_64' if args.intel else 'arm64'}, {args.gap} ms between keys, {args.rest} s after each; entries took {min(e['ms'] for e in entries.made):.0f} to {max(e['ms'] for e in entries.made):.0f} ms")
        for (group, end), total in sorted(totals.items()):
            print(f"{group:16} {end:7} {dict(total)}")
        print("values given for another cell:", len(wrong), wrong[:3])
        failed = wrong or any(total["whole"] + total["keys lost before 4D"] != total["entries"] or not total["whole"] for total in totals.values())
        print("FAIL" if failed else "PASS")
        sys.exit(1 if failed else 0)
    finally:
        for client_process in (watch, poll):
            if client_process:
                client_process.kill()
        process.kill()
        process.wait()
        log.close()


if __name__ == "__main__":
    main()
