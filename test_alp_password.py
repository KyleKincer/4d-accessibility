#!/usr/bin/env python3
"""Check that text AreaList Pro hides as a password is never published.

The fixture holds one made-up word in cells hidden by a column format, a cell format and an
area default, beside an ordinary column. In 4D, dormant and awake, the test reads every element
and attribute the bridge publishes, with the cells closed and with a hidden cell open for
typing, and listens to its value notifications. The word, or a mark for each of its characters,
must appear in none of them. The ordinary column must still be read.

    python3 build_component.py --area-list ...
    python3 test_alp_password.py --server "/Applications/4D/4D Server.app" --run

Both kinds of form run, interpreted and compiled: "auto" has no bridge code, methods or
options; "configured" starts the bridge from the form with options.grids of kind areaList.
--kit checks a released kit's plugin and components instead of build/. Its configured form
needs that release's own host methods: run this file from a checkout of its tag.
"""
import argparse
import ctypes as c
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import threading
import time

from build_component import BUILD, ROOT, find_alp_plugin, literal, project_at, run_utility
from install_host_methods import AREA_METHODS

sys.path.insert(0, str(ROOT / "tests"))
import mac_ax as ax
from fixture_desktop import activate, wait_for_start, wake

TITLE, WORD, ROWS = "AXB hidden text", "marzipan", 40
FIXTURE = BUILD / "alp-password-fixture"
ARRAYS = {"aKey": "TEXT", "aPlain": "TEXT", "aColumn": "TEXT", "aCell": "TEXT", "aDefault": "LONGINT"}

STARTUP = "var $i; $window : Integer\nON ERR CALL(\"PwError\")\n" + "".join(f"ARRAY {kind}({name}; {ROWS})\n" for name, kind in ARRAYS.items()) + f"""For ($i; 1; {ROWS})
 aKey{{$i}}:="key"+String($i)
 aPlain{{$i}}:="Plain "+String($i)
 aColumn{{$i}}:="{WORD}"+String($i)
 aCell{{$i}}:="{WORD}"+String($i)
 aDefault{{$i}}:=77310000+$i
End for
aCell{{1}}:="Shown"
$window:=Open form window("Hidden"; Plain form window)
DIALOG("Hidden"; New object("note"; "Ordinary note"))
QUIT 4D
"""

FORM = """var $error; $i : Integer
var $area : Pointer
var $file : 4D.File
var $command; $state; $options; $grid : Object
Case of
 : (Form event code=On Load)
  $area:=OBJECT Get pointer(Object named; "Lines")
  Form.area:=$area->
  AL_SetAreaTextProperty(Form.area; ALP_Area_DefFmtLong; Char(8226))
  For ($i; 1; 5)
   $error:=AL_SetArraysNam(Form.area; $i; 1; Choose($i; ""; "aKey"; "aPlain"; "aColumn"; "aCell"; "aDefault"))
   AL_SetColumnTextProperty(Form.area; $i; ALP_Column_HeaderText; Choose($i; ""; "Key"; "Plain"; "By column"; "By cell"; "By default"))
   AL_SetColumnRealProperty(Form.area; $i; ALP_Column_Width; 110)
   AL_SetColumnLongProperty(Form.area; $i; ALP_Column_Enterable; 1)
  End for
  AL_SetAreaLongProperty(Form.area; ALP_Area_EntryClick; 2)
  AL_SetColumnTextProperty(Form.area; 3; ALP_Column_Format; Char(8226))
  // AreaList shows this cell, since its own format replaces the column's. The bridge still
  // withholds it: the column is a password's.
  AL_SetCellTextProperty(Form.area; 3; 3; ALP_Cell_Format; "@@@@@@@@@@@@@@")
  For ($i; 2; """ + str(ROWS) + """)
   AL_SetCellTextProperty(Form.area; $i; 4; ALP_Cell_Format; Char(8226))
  End for
//CONFIGURE
  SET TIMER(6)
 : (Form event code=On Timer)
  $file:=File("/RESOURCES/command.json")
  If ($file.exists)
   $command:=JSON Parse($file.getText())
   $file.delete()
   // 4D moves its focus after this event, so an editor is opened by a later command.
   If ($command.focus#"")
    GOTO OBJECT(*; String($command.focus))
   Else
    AL_SetAreaTextProperty(Form.area; ALP_Area_EntryGotoCell; String($command.cell))
   End if
  End if
  $state:=New object("compiled"; Is compiled mode; "row"; 0; "column"; 0; "length"; 0; "started"; Form.started; "focus"; OBJECT Get name(Object with focus))
  If (AL_GetAreaLongProperty(Form.area; ALP_Area_EntryInProgress)=1)
   $state.row:=AL_GetAreaLongProperty(Form.area; ALP_Area_EntryRow)
   $state.column:=AL_GetAreaLongProperty(Form.area; ALP_Area_EntryColumn)
   $state.length:=Length(AL_GetAreaTextProperty(Form.area; ALP_Area_EntryText))
  End if
//STATE
  File("/RESOURCES/state.json").setText(JSON Stringify($state))
End case
"""

CONFIGURE = """  $grid:=New object("kind"; "areaList"; "label"; "Lines"; "keys"; ->aKey)
  $options:=New object("label"; "Hidden text"; "onError"; Formula(PwFailed($1)); "grids"; New object("Lines"; $grid))
  Form.started:=AXB_Form("start"; $options)
"""
# The row summaries a form can publish itself, a cell AreaList cannot find, and a key column
# that is hidden text: its keys would be the rows' identifiers.
STATE = """  If (File("/RESOURCES/summaries.txt").exists)
   $options:=New object("id"; "summary"; "label"; "Summary"; "columnCount"; 5; "keyColumn"; 1; "keySource"; AL_GetColumnTextProperty(Form.area; 1; ALP_Column_Source); \\
    "labelColumns"; New collection(New object("column"; 2; "source"; AL_GetColumnTextProperty(Form.area; 2; ALP_Column_Source)); New object("column"; 3; "source"; AL_GetColumnTextProperty(Form.area; 3; ALP_Column_Source)); New object("column"; 4; "source"; AL_GetColumnTextProperty(Form.area; 4; ALP_Column_Source))))
   $state.summaries:=AXB_ALPRows(Form.area; "Lines"; ->aKey; $options)
   $options.keyColumn:=3
   $options.keySource:=AL_GetColumnTextProperty(Form.area; 3; ALP_Column_Source)
   $state.hiddenKeys:=AXB_ALPRows(Form.area; "Lines"; ->aColumn; $options)
   $state.hiddenGrids:=New collection
   For ($i; 0; 2)
    $grid:=New object("objectName"; "Lines"; "id"; "grid"; "label"; "Lines"; "keys"; Choose($i; ->aKey; ->aColumn; ->aCell))
    $options:=AXB_ALPGrid("describe"; $grid; New object("generation"; "test"; "order"; 1; "orderState"; ""); New object)
    $state.hiddenGrids.push(New object("label"; $options.nodes[0].label; "rows"; Choose($options.nodes[0].grid=Null; 0; AL_GetAreaLongProperty(Form.area; ALP_Area_Rows))))
   End for
   $state.unreadable:=AXB_ALPProtected(Form.area; 1; 99)
  End if
"""


def prepare(server, vendor, plugin, components, configured, *, arrays=ARRAYS, startup=STARTUP, form=FORM, objects=None, extra=None, catalog=None, forms=None, events=("onLoad", "onTimer")):
    """The compiled fixture project. test_alp_sources.py, test_alp_cells.py and test_alp_fields.py pass their own parts."""
    if FIXTURE.exists():
        shutil.rmtree(FIXTURE)
    project = project_at(FIXTURE, "HiddenText")
    if catalog:
        (FIXTURE / "Project/Sources/catalog.4DCatalog").write_text(catalog)
    sources = FIXTURE / "Project/Sources"
    methods = sources / "Methods"
    for folder, items in (("Plugins", [plugin, vendor]), ("Components", components)):
        (FIXTURE / folder).mkdir()
        for item in items:
            shutil.copytree(item, FIXTURE / folder / item.name)
    declarations = [f"ARRAY {kind}({name}; 0)" for name, kind in arrays.items()] + ["C_OBJECT(PwFailed; $1)"]
    form_method = form
    for name, text in (extra or {}).items():
        (methods / f"{name}.4dm").write_text(text)
    if configured:
        for method in (ROOT / "host/OptionalMethods").glob("*.4dm"):
            shutil.copy2(method, methods / method.name)
        for name in AREA_METHODS:
            shutil.copy2(ROOT / f"host/Methods/{name}.4dm", methods / f"{name}.4dm")
        declarations += [line for line in (ROOT / "host/Methods/Compiler_AXB.4dm").read_text().splitlines()
                         if any(f"({name};" in line for name in AREA_METHODS)]
        form_method = form_method.replace("//CONFIGURE\n", CONFIGURE)
        if "AXB_ALPProtected" in AREA_METHODS:
            form_method = form_method.replace("//STATE\n", STATE)
    (methods / "Compiler_Pw.4dm").write_text("\n".join(declarations) + "\n")
    (methods / "PwForm.4dm").write_text(form_method)
    (methods / "PwError.4dm").write_text('File("/RESOURCES/error.json").setText(JSON Stringify(New object("error"; Error; "method"; Error method; "line"; Error line; "doing"; Form.doing)))\n')
    (methods / "PwFailed.4dm").write_text('#DECLARE($failure : Object)\nFile("/RESOURCES/error.json").setText(JSON Stringify($failure))\n')
    (sources / "DatabaseMethods").mkdir()
    (sources / "DatabaseMethods/onStartup.4dm").write_text(startup)
    (sources / "Forms/Hidden").mkdir(parents=True)
    (sources / "Forms/Hidden/form.4DForm").write_text(json.dumps({
        "windowTitle": TITLE, "width": 640, "height": 360, "method": "PwForm", "events": list(events),
        "pages": [None, {"objects": objects or {
            "Note": {"type": "input", "dataSource": "Form.note", "left": 10, "top": 10, "width": 200, "height": 22},
            "Lines": {"type": "plugin", "pluginAreaKind": "%AreaListPro", "dataSource": "", "dataSourceTypeHint": "integer",
                      "left": 10, "top": 45, "width": 600, "height": 300, "events": ["onPluginArea"]}}}]}, indent=2) + "\n")
    for name, definition in (forms or {}).items():
        (sources / "Forms" / name).mkdir()
        (sources / "Forms" / name / "form.4DForm").write_text(json.dumps(definition, indent=2) + "\n")
    info = plistlib.loads((server / "Contents/Info.plist").read_bytes())
    with tempfile.TemporaryDirectory(prefix="alp-password-", dir=BUILD) as temporary:
        driver = Path(temporary)
        project_at(driver, "Driver")
        archives = "; ".join(f"File({literal(FIXTURE / 'Components' / item.name / (item.stem + '.4DZ'))})" for item in components)
        result = run_utility(server / "Contents/MacOS" / info["CFBundleExecutable"], driver,
            '$options:=New object("targets"; New collection("arm64_macOS_lib"; "x86_64_generic"); "typeInference"; "none")\n'
            f'$options.plugins:=Folder({literal(FIXTURE / "Plugins")})\n$options.components:=New collection({archives})\n'
            f'$result:=Compile project(File({literal(project)}); $options)', 120)
    problems = [e for e in result.get("errors") or [] if e.get("isError", True)]
    if result.get("success") is not True or problems:
        raise SystemExit("FAIL: fixture compilation: " + json.dumps(problems or result, indent=2))
    return project


class Listener:
    """What the bridge's value and selection notifications carry when they arrive."""
    def __init__(self, pid):
        self.values, self.stopped = [], False
        callback_type = c.CFUNCTYPE(None, c.c_void_p, c.c_void_p, c.c_void_p, c.c_void_p)
        create = ax.signature(ax.AX, "AXObserverCreate", c.c_int, c.c_int, callback_type, c.POINTER(c.c_void_p))
        add = ax.signature(ax.AX, "AXObserverAddNotification", c.c_int, c.c_void_p, c.c_void_p, c.c_void_p, c.c_void_p)
        source = ax.signature(ax.AX, "AXObserverGetRunLoopSource", c.c_void_p, c.c_void_p)
        loop = ax.signature(ax.CF, "CFRunLoopGetCurrent", c.c_void_p)
        attach = ax.signature(ax.CF, "CFRunLoopAddSource", None, c.c_void_p, c.c_void_p, c.c_void_p)
        spin = ax.signature(ax.CF, "CFRunLoopRunInMode", c.c_int32, c.c_void_p, c.c_double, c.c_bool)
        mode = c.c_void_p.in_dll(ax.CF, "kCFRunLoopDefaultMode")

        def receive(_observer, element, name, _context):
            item = ax.Element(ax.retain(element))
            self.values.append((ax.convert(name), attributes(item)))

        def run():
            observer = c.c_void_p()
            assert create(pid, self.callback, c.byref(observer)) == 0
            for name in ("AXValueChanged", "AXSelectedTextChanged", "AXFocusedUIElementChanged"):
                key = ax.make_string(None, name.encode(), ax.UTF8)
                add(observer, self.application.pointer, key, None)
            attach(loop(), source(observer), mode)
            while not self.stopped:
                spin(mode, 0.2, False)

        self.callback, self.application = callback_type(receive), ax.application(pid)
        self.thread = threading.Thread(target=run, daemon=True)
        self.thread.start()

    def stop(self):
        self.stopped = True
        self.thread.join(5)


NAMES = ("AXRole", "AXSubrole", "AXIdentifier", "AXTitle", "AXDescription", "AXHelp", "AXValue", "AXValueDescription",
         "AXSelectedText", "AXSelectedTextRange", "AXNumberOfCharacters", "AXPlaceholderValue")


def attributes(element):
    return {name: value for name in NAMES if (value := element.read(name)) not in (None, "")}


def leaks(facts):
    """The attributes that hold the hidden text, a mark for its characters or their count."""
    found = {name: value for name, value in facts.items()
             if isinstance(value, str) and (WORD in value.lower() or "7731" in value or "••" in value or value == "•")}
    # A cell not read yet says "Loading", which is not its text. One cell of these columns has no
    # password format and reads "Shown".
    if any(f"/column.{n}" in facts.get("AXIdentifier", "") for n in (3, 4, 5)) and facts.get("AXValue") not in ("Loading", "Shown"):
        found |= {name: facts[name] for name in ("AXNumberOfCharacters",) if facts.get(name)}
        if facts.get("AXSelectedTextRange") not in (None, (0, 0)):
            found["AXSelectedTextRange"] = facts["AXSelectedTextRange"]
    return found


def tree(window):
    pending, facts = [window], []
    while pending and len(facts) < 4000:
        element = pending.pop()
        facts.append(attributes(element))
        pending.extend(e for e in element.read("AXChildren") or [] if isinstance(e, ax.Element))
    return facts


def demo_title():
    version = plistlib.loads((FIXTURE / "Plugins/ALP.bundle/Contents/Info.plist").read_bytes())["CFBundleShortVersionString"]
    return version if version.startswith("AreaList") else "AreaList Pro " + version


def launch(project, compiled, arch="arm64", data=("--dataless",)):
    with (BUILD / "alp-password.log").open("w") as log:
        return subprocess.Popen(["/usr/bin/arch", "-" + arch, "/Applications/4D/4D.app/Contents/MacOS/4D", "--project", str(project), *data,
                                 "--opening-mode", "compiled" if compiled else "interpreted", "--webadmin-auto-start", "false"], stdout=log, stderr=log)


def run(project, compiled, configured, report, old=False):
    resources = FIXTURE / "Resources"
    for name in ("state.json", "error.json", "command.json", "summaries.txt"):
        (resources / name).unlink(missing_ok=True)
    label = f"{'configured' if configured else 'auto'} {'compiled' if compiled else 'interpreted'}"
    results = report[label] = []

    def check(condition, message, detail=None):
        results.append({"passed": bool(condition), "name": message, **({"detail": detail} if detail and not condition else {})})
        print(f"{'PASS' if condition else 'FAIL'}: {label}: {message}" + (f" {detail}" if detail and not condition else ""), flush=True)

    def state():
        try:
            return json.loads((resources / "state.json").read_text(encoding="utf-8-sig"))
        except (OSError, ValueError):
            return {}

    def send(**command):
        partial = resources / "command.tmp"
        partial.write_text(json.dumps({"focus": "", "cell": "", **command}))
        partial.rename(resources / "command.json")

    def open_cell(row, column):
        """Close any open cell, then open this one through AreaList itself; 0, 0 only closes."""
        send(focus="Note")
        ax.wait_for(lambda: state().get("focus") == "Note" and not state()["row"], "The editor did not close", timeout=15)
        if row:
            send(focus="Lines")
            ax.wait_for(lambda: state().get("focus") == "Lines", "The area did not take the focus", timeout=15)
            send(cell=f"{row},{column}")
            ax.wait_for(lambda: (state().get("row"), state().get("column")) == (row, column), f"Cell {row}, {column} did not open", timeout=15)
        time.sleep(1.5)  # Several publication cycles.

    process = launch(project, compiled)
    listener = None
    try:
        app = ax.application(process.pid)
        ax.wait_for(lambda: app.read("AXWindows"), "4D opened no window", timeout=60)
        time.sleep(1)
        app.set_boolean("AXFrontmost", True)  # The vendor's demonstration notice needs it.
        time.sleep(1)
        wait_for_start(process, project, state, BUILD, timeout=60, awake=False, area_list_demo=True, area_list_title=demo_title())
        check(ax.wait_for(state, "The state file was not written", timeout=10)["compiled"] is compiled, "4D runs in the intended mode")
        window = next(w for w in app.read("AXWindows") if w.read("AXTitle") == TITLE)

        # Dormant: a client that asks only what has the focus and what is at a point.
        open_cell(2, 3)
        light = ax.wait_for(lambda: app.read("AXBLightAnswers") in (1, 2) or old, "Light answers are not ready", timeout=30) and not old
        if light:
            focused = app.read("AXFocusedUIElement")
            facts = attributes(focused) if focused else {}
            x, y = window.read("AXPosition")
            points = [attributes(app.at_position(x + 10 + 110 * i + 60, y + 28 + 45 + 20 + 9 + 18)) for i in range(5)]
            check(state()["length"] == len(WORD) + 1 and not leaks(facts) and not any(map(leaks, points)), "dormant answers hold no hidden text", [facts, *points])
            check(app.read("AXBLightAnswers") == 1, "those answers left the bridge dormant")

        # Awake, with the hidden cell still open for typing.
        listener = Listener(process.pid)
        wake(process)
        table = ax.wait_for(lambda: window.find("/Lines"), "The area was not published", timeout=30)
        ax.wait_for(lambda: table.count("AXRows") == ROWS, "The rows were not published", timeout=15)

        def content(column, row):
            cell = table.cell(column - 1, row - 1)
            ax.wait_for(lambda: cell.read("AXHelp") != "Loading cell value", "Cell did not load", timeout=15)
            return cell, cell.read("AXChildren")[0]

        for column, name in ((3, "column"), (4, "cell"), (5, "area default")):
            open_cell(2, column)
            cell, text = content(column, 2)
            facts = [attributes(cell), attributes(text)]
            check(not any(map(leaks, facts)), f"an open cell hidden by its {name} format publishes no text, selection or length", facts)
            check(text.read("AXRole") == "AXTextField" and text.read("AXSubrole") == "AXSecureTextField", f"an open cell hidden by its {name} format is a secure field", facts)
            focused = app.read("AXFocusedUIElement")
            facts = attributes(focused) if focused else {}
            check(facts.get("AXSubrole") == "AXSecureTextField" and f"/cell/2/column.{column}/" in facts.get("AXIdentifier", "").replace("key2", "2"),
                  f"the focus is on that secure field, hidden by its {name} format", facts)
        open_cell(3, 3)
        facts = [attributes(e) for e in content(3, 3)]
        check(not any(map(leaks, facts)), "an open cell that replaces its column's password format stays withheld", facts)

        open_cell(2, 2)
        cell, text = content(2, 2)
        ax.wait_for(lambda: text.read("AXValue") == "Plain 2", "The ordinary editor's text is missing", timeout=10)
        check(text.read("AXSubrole") is None and text.read("AXNumberOfCharacters") == 7, "an ordinary open cell keeps its text", attributes(text))
        open_cell(0, 0)
        for row in range(1, 9):
            for column in range(1, 6):
                content(column, row)
        published = tree(window)
        found = [leaks(facts) for facts in published if leaks(facts)]
        check(len(published) > 80 and not found, f"no published element holds hidden text or its length ({len(published)} read)", found[:4])
        check(sum(facts.get("AXValue") == "Plain 4" for facts in published) >= 1, "ordinary cells keep their text")
        noticed = [(name, leaks(facts)) for name, facts in list(listener.values) if leaks(facts)]
        check(listener.values and not noticed, f"no notification leads to hidden text ({len(listener.values)} received)", noticed[:4])
        if configured:
            check(state()["started"]["ok"] is True, "the form's own configuration started the bridge")
            (resources / "summaries.txt").write_text("")
            if "AXB_ALPProtected" in AREA_METHODS:
                ax.wait_for(lambda: state().get("summaries"), "Row summaries were not described", timeout=10)
                summaries = [node["value"] for node in state()["summaries"] if node["role"] == "row"]
                check(len(summaries) > 5 and summaries[3] == "Plain 4", "row summaries leave out hidden text", state()["summaries"][:4])
                hidden = state()["hiddenKeys"]
                check(len(hidden) == 1 and hidden[0]["enabled"] is False and hidden[0]["label"] != "Grid key column changed", "a hidden key column gives no row identifiers", hidden[:2])
                grids = state()["hiddenGrids"]
                check([g["rows"] for g in grids] == [ROWS, 0, 0] and all(g["label"].endswith("row keys are protected text") for g in grids[1:]),
                      "a grid keyed by text hidden by its column or cells is refused", grids)
                check(state()["unreadable"] is True, "a format that cannot be read counts as hidden")
        check(not (resources / "error.json").exists(), "the fixture reports no error", (resources / "error.json").read_text() if (resources / "error.json").exists() else None)
    except (AssertionError, RuntimeError) as error:
        check(False, "the run finished", str(error))
    finally:
        if listener:
            listener.stop()
        if process.poll() is None:
            process.terminate()
            process.wait(timeout=30)
    return all(item["passed"] for item in results)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--server", type=Path, required=True, help="4D Server.app, used to compile the fixture")
    parser.add_argument("--run", action="store_true")
    parser.add_argument("--area-list-plugin", type=Path, default=find_alp_plugin(), help="The vendor's ALP.bundle")
    parser.add_argument("--form", choices=("auto", "configured"), action="append", help="default: both")
    parser.add_argument("--mode", choices=("interpreted", "compiled"), action="append", help="default: both")
    parser.add_argument("--kit", type=Path, help="A folder that holds a release's plugin and components, instead of build/")
    args = parser.parse_args()
    if not args.run or not ax.trusted() or not args.area_list_plugin:
        parser.error("--run, Accessibility permission and AreaList Pro are required")
    if subprocess.run(["pgrep", "-x", "4D"], capture_output=True).returncode == 0:
        parser.error("Close 4D before launching this owned fixture")

    def package(name):
        return next(args.kit.rglob(name)) if args.kit else BUILD / name

    plugin, components = package("AccessibilityBridge.bundle"), [package("AccessibilityBridge.4dbase"), package("AccessibilityBridge_ALP.4dbase")]
    # Releases before 0.44.0 answer nothing while dormant.
    release = plistlib.loads((plugin / "Contents/Info.plist").read_bytes())["CFBundleShortVersionString"]
    old = bool(args.kit) and tuple(map(int, release.split(".")[:2])) < (0, 44)
    report, passed = {}, True
    for form in args.form or ("auto", "configured"):
        project = prepare(args.server.expanduser().resolve(), args.area_list_plugin.expanduser().resolve(), plugin, components, form == "configured")
        for mode in args.mode or ("interpreted", "compiled"):
            passed = run(project, mode == "compiled", form == "configured", report, old) and passed
    (BUILD / "alp-password-report.json").write_text(json.dumps(report, indent=2) + "\n")
    print("PASS" if passed else "FAIL", json.dumps({k: f"{sum(i['passed'] for i in v)}/{len(v)}" for k, v in report.items()}))
    raise SystemExit(0 if passed else 1)


if __name__ == "__main__":
    main()
