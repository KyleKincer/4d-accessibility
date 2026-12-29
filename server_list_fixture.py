"""A client/server fixture: a list box on the current selection of a database table.

measure_cost.py's other forms list an in-memory collection, which costs 4D Server nothing.
This project puts 500 records on a local 4D Server and shows them, on a remote client, in a
list box bound to the current selection with a highlight set. 4D Server's own request log
counts what the client asks it for, and names the processes the client starts.

Shared by measure_cost.py and test_server_list_fixture.py. Uses synthetic data, listens on
this Mac only, and refuses to run while another 4D or 4D Server does.
"""
from datetime import datetime
import json
import os
from pathlib import Path
import plistlib
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import uuid

from build_component import BUILD, PACKAGE, ROOT, literal, project_at, run_utility, sha

sys.path.insert(0, str(ROOT / "tests"))
import mac_ax as ax

APPLICATION = Path("/Applications/4D/4D.app/Contents/MacOS/4D")
PORT = 19813  # 4D Server's application server, which a project keeps unless its settings say otherwise.
ROWS = 500
TITLE = "AXB server list"
READ_PROCESS = "AXB selection read"

# Every client runs the same startup; the first to claim the main role shows the list, any other
# only edits records. Commands arrive as files in a folder outside the project: a remote client
# reads its Resources from its own cache, and polling a local file asks the server for nothing.
STARTUP = """var $role : Text
var $process : Integer
ON ERR CALL("ServerListError")
$role:="main"
If (File(ServerListFolder+"main.json").exists)
 $role:="other"
End if
File(ServerListFolder+$role+".json").setText(JSON Stringify(New object("role"; $role; "compiled"; Is compiled mode; "remote"; Application type=4D Remote mode)))
$process:=New process("ServerListCommands"; 0; "$Commands"; $role)
If ($role="main")
 $process:=New process("ServerListShow"; 0; "Server list")
End if
"""

SERVER_STARTUP = """var $i; $process : Integer
var $item; $saved : Object
ON ERR CALL("ServerListError")
If (ds.AXBLItem.all().length=0)
 For ($i; 1; %d)
  $item:=ds.AXBLItem.new()
  $item.id:=$i
  $item.name:="Record "+String($i; "0000")
  $item.amount:=$i+0.25
  $saved:=$item.save()
 End for
End if
$process:=New process("ServerListServer"; 0; "$ServerCommands")
""" % ROWS

METHODS = {
    "ServerListError": """File(ServerListFolder+"error.json").setText(JSON Stringify(New object("error"; Error; "method"; Error method; "line"; Error line; "remote"; Application type=4D Remote mode)))
ABORT
""",
    # The server's own process: turns its request log on and off, which also writes it out.
    "ServerListServer": """var $command : Text
While (Not(Process aborted))
 $command:=ServerListTake("server")
 Case of
  : ($command="log1")
   SET DATABASE PARAMETER(4D Server log recording; 1)
   ServerListDone("server")
  : ($command="log0")
   SET DATABASE PARAMETER(4D Server log recording; 0)
   ServerListDone("server")
 End case
 DELAY PROCESS(Current process; 10)
End while
""",
    "ServerListTake": """#DECLARE($role : Text) -> $command : Text
var $file : 4D.File
$command:=""
$file:=File(ServerListFolder+$role+".command")
If ($file.exists)
 $command:=$file.getText()
 $file.delete()
End if
""",
    "ServerListDone": """#DECLARE($role : Text)
File(ServerListFolder+$role+".done").setText("done")
""",
    "ServerListCommands": """#DECLARE($role : Text)
var $command : Text
ON ERR CALL("ServerListError")
While (Not(Process aborted))
 $command:=ServerListTake($role)
 Case of
  : ($command="")
  : ($command="quit")
   ServerListDone($role)
   QUIT 4D
  : (Position("save:"; $command)=1)
   // Another process's edit: the list's own process neither loads nor saves the record.
   READ WRITE([AXBLItem])
   QUERY([AXBLItem]; [AXBLItem]id=Num(Substring($command; 6; Position("="; $command)-6)))
   [AXBLItem]name:=Substring($command; Position("="; $command)+1)
   SAVE RECORD([AXBLItem])
   UNLOAD RECORD([AXBLItem])
   ServerListDone($role)
  : (Position("delete:"; $command)=1)
   READ WRITE([AXBLItem])
   QUERY([AXBLItem]; [AXBLItem]id=Num(Substring($command; 8)))
   DELETE RECORD([AXBLItem])
   ServerListDone($role)
  Else
   CALL FORM(Storage.list.window; "ServerListAct"; $command)
 End case
 DELAY PROCESS(Current process; 10)
End while
""",
    "ServerListAct": """#DECLARE($command : Text)
ARRAY LONGINT($records; 0)
Case of
 : ($command="sort")
  ORDER BY([AXBLItem]; [AXBLItem]id; <)
 : (Position("edit:"; $command)=1)
  // The list's own process edits the record, as an input form opened from the list does.
  READ WRITE([AXBLItem])
  GOTO SELECTED RECORD([AXBLItem]; Num(Substring($command; 6; Position("="; $command)-6)))
  [AXBLItem]name:=Substring($command; Position("="; $command)+1)
  SAVE RECORD([AXBLItem])
  UNLOAD RECORD([AXBLItem])
 : (Position("select:"; $command)=1)
  LISTBOX SELECT ROW(*; "Items"; Num(Substring($command; 8)); lk replace selection)
 : (Position("filter:"; $command)=1)
  QUERY([AXBLItem]; [AXBLItem]id<=Num(Substring($command; 8)))
  ORDER BY([AXBLItem]; [AXBLItem]id; >)
 : ($command="state")
  File(ServerListFolder+"state.json").setText(JSON Stringify(New object("count"; Records in selection([AXBLItem]); "highlighted"; Records in set("AXBL_Highlight"); "record"; Record number([AXBLItem]); "selected"; Selected record number([AXBLItem]); "status"; ServerListStatus)))
End case
ServerListDone("main")
""",
    "ServerListShow": """var $window : Integer
ON ERR CALL("ServerListError")
READ ONLY([AXBLItem])
ALL RECORDS([AXBLItem])
ORDER BY([AXBLItem]; [AXBLItem]id; >)
CREATE EMPTY SET([AXBLItem]; "AXBL_Highlight")
$window:=Open form window("List"; Plain form window)
Use (Storage)
 Storage.list:=New shared object("window"; $window)
End use
DIALOG("List"; New object("note"; "Note"))
CLOSE WINDOW($window)
""",
    "ServerListForm": """If (Form event code=On Load)
 File(ServerListFolder+"shown.json").setText("{}")
End if
""",
}

COMPILER = """C_TEXT(ServerListFolder; $0)
C_TEXT(ServerListStatus; $0)
C_TEXT(ServerListTake; $0; $1)
C_TEXT(ServerListDone; $1)
C_TEXT(ServerListCommands; $1)
C_TEXT(ServerListAct; $1)
"""


def form():
    columns = [{"name": name, "dataSource": "[AXBLItem]" + field, "dataSourceTypeHint": hint, "width": width,
                "enterable": field == "name", "header": {"name": name + "Header", "text": label}}
               for name, field, label, width, hint in (("ItemID", "id", "ID", 90, "integer"), ("ItemName", "name", "Name", 420, "text"),
                                                       ("ItemAmount", "amount", "Amount", 200, "number"))]
    return {"windowTitle": TITLE, "width": 780, "height": 560, "method": "ServerListForm", "events": ["onLoad"], "pages": [None, {"objects": {
        "Items": {"type": "listbox", "listboxType": "currentSelection", "table": 1, "highlightSet": "AXBL_Highlight", "left": 20, "top": 20,
                  "width": 740, "height": 440, "rowHeight": "20px", "headerHeight": "22px", "showHeaders": True, "selectionMode": "multiple",
                  "scrollbarVertical": "visible", "columns": columns},
        "Note": {"type": "input", "dataSource": "Form.note", "left": 20, "top": 480, "width": 500, "height": 24},
        "Close": {"type": "button", "text": "Close", "action": "cancel", "left": 660, "top": 510, "width": 100, "height": 28}}}]}


def running():
    return any(subprocess.run(["pgrep", "-x", name], capture_output=True).returncode == 0 for name in ("4D", "4D Server"))


def listening():
    with socket.socket() as probe:
        probe.settimeout(0.5)
        return probe.connect_ex(("127.0.0.1", PORT)) == 0


def prepare(server, name="server-list", bridge=True, native=BUILD / "AccessibilityBridge.bundle", component=PACKAGE):
    """The project, with the bridge as a drop-in: the plugin and compiled component, no host methods or areas."""
    fixture = BUILD / name
    if fixture.exists():
        fixture.rename(BUILD / (name + "-previous-" + uuid.uuid4().hex))
    project = project_at(fixture, "ServerList")
    sources = project.parent / "Sources"
    table, key = uuid.uuid4().hex.upper(), uuid.uuid4().hex.upper()
    fields = "".join(f'<field name="{field}" uuid="{key if number == 1 else uuid.uuid4().hex.upper()}" type="{kind}" id="{number}"'
                     + (' unique="true" never_null="true"' if number == 1 else "") + "/>"
                     for number, field, kind in ((1, "id", 4), (2, "name", 10), (3, "amount", 6)))
    (sources / "catalog.4DCatalog").write_text(
        '<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE base SYSTEM "http://www.4d.com/dtd/2007/base.dtd">\n'
        f'<base name="ServerList" uuid="{uuid.uuid4().hex.upper()}" collation_locale="en"><schema name="DEFAULT_SCHEMA"/>'
        f'<table name="AXBLItem" uuid="{table}" id="1">{fields}<primary_key field_name="id" field_uuid="{key}"/></table>'
        f'<index kind="regular" unique_keys="true" name="AXBL_PK" uuid="{uuid.uuid4().hex.upper()}" type="7">'
        f'<field_ref uuid="{key}" name="id"><table_ref uuid="{table}" name="AXBLItem"/></field_ref></index></base>\n')
    folder = fixture / "exchange"
    folder.mkdir()
    (sources / "DatabaseMethods").mkdir()
    (sources / "DatabaseMethods/onStartup.4dm").write_text(STARTUP)
    (sources / "DatabaseMethods/onServerStartup.4dm").write_text(SERVER_STARTUP)
    methods = dict(METHODS)
    methods["ServerListFolder"] = f"#DECLARE() -> $path : Text\n$path:={literal(str(folder.resolve()) + '/')}\n"
    methods["ServerListStatus"] = "#DECLARE() -> $status : Text\n$status:=" + ("AXB Status" if bridge else '""') + "\n"
    methods["Compiler_ServerList"] = COMPILER
    for method, text in methods.items():
        (sources / "Methods" / f"{method}.4dm").write_text(text)
    (sources / "Forms/List").mkdir(parents=True)
    (sources / "Forms/List/form.4DForm").write_text(json.dumps(form(), indent=2) + "\n")
    (fixture / "Plugins").mkdir()
    (fixture / "Components").mkdir()
    if bridge:
        shutil.copytree(native, fixture / "Plugins/AccessibilityBridge.bundle")
        shutil.copytree(component, fixture / "Components/AccessibilityBridge.4dbase")
    executable = server / "Contents/MacOS" / plistlib.loads((server / "Contents/Info.plist").read_bytes())["CFBundleExecutable"]
    with tempfile.TemporaryDirectory(prefix="server-list-compile-", dir=BUILD) as temporary:
        driver = Path(temporary)
        project_at(driver, "Driver")
        result = run_utility(executable, driver,
            '$options:=New object("targets"; New collection("arm64_macOS_lib"; "x86_64_generic"); "typeInference"; "none")\n'
            f'$options.plugins:=Folder({literal(fixture / "Plugins")})\n'
            + (f'$options.components:=New collection(File({literal(fixture / "Components/AccessibilityBridge.4dbase/AccessibilityBridge.4DZ")}))\n'
               if bridge else "$options.components:=New collection\n")
            + f"$result:=Compile project(File({literal(project)}); $options)", 120)
    if not (result.get("success") is True and not [e for e in result.get("errors") or [] if e.get("isError", True)]):
        raise SystemExit("FAIL: server list compilation\n" + json.dumps(result, indent=2))
    return fixture, project


class ServerList:
    """A local 4D Server and its remote clients, stopped on exit."""

    def __init__(self, server, fixture, project, *, compiled=True, intel=False, environment=None):
        self.server, self.fixture, self.project = Path(server), fixture, project
        self.compiled, self.architecture = compiled, "-x86_64" if intel else "-arm64"
        self.environment = {**os.environ, **(environment or {})}
        self.folder, self.processes, self.client = fixture / "exchange", [], None

    def __enter__(self):
        if running() or listening():
            raise SystemExit("Close 4D and 4D Server before this client/server fixture")
        for path in self.folder.iterdir():
            path.unlink()
        try:
            info = plistlib.loads((self.server / "Contents/Info.plist").read_bytes())
            self._launch("server", [str(self.server / "Contents/MacOS" / info["CFBundleExecutable"]), "--project", str(self.project),
                                    "--data", str(self.fixture / "synthetic.4dd"), *([] if (self.fixture / "synthetic.4dd").exists() else ["--create-data"]),
                                    "--opening-mode", "compiled" if self.compiled else "interpreted", "--webadmin-auto-start", "false", "--headless"])
            self.wait(listening, "4D Server did not start listening", 120)
            link = self.folder / "ServerList.4DLink"
            link.write_text('<?xml version="1.0" encoding="UTF-8"?>\n<database_shortcut is_remote="true" '
                            f'server_database_name="ServerList" server_path="127.0.0.1:{PORT}"/>\n')
            self.client = self._launch("client", [str(APPLICATION), str(link)])
            self.wait(lambda: (self.folder / "shown.json").exists(), "The remote client did not show its list", 120)
            started = json.loads((self.folder / "main.json").read_text(encoding="utf-8-sig"))
            assert started["remote"] and started["compiled"] is self.compiled, started
            time.sleep(3)  # Let the form finish opening.
            return self
        except BaseException:
            self.__exit__(None, None, None)
            raise

    def __exit__(self, *_):
        # Clients first: a client whose server goes away stops on an alert.
        for process in reversed(self.processes):
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=30)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=10)

    def _launch(self, name, command):
        with (self.fixture / f"{name}.log").open("w") as log:
            process = subprocess.Popen(["/usr/bin/arch", self.architecture, *command], stdout=log, stderr=log, env=self.environment)
        self.processes.append(process)
        return process

    def wait(self, predicate, message, timeout=20):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            error = self.folder / "error.json"
            if error.exists():
                raise AssertionError(error.read_text(encoding="utf-8-sig"))
            if any(p.poll() is not None for p in self.processes):
                raise AssertionError(message + ": 4D quit")
            value = predicate()
            if value:
                return value
            time.sleep(0.1)
        raise AssertionError(message)

    def do(self, command, role="main"):
        done = self.folder / f"{role}.done"
        done.unlink(missing_ok=True)
        # Renamed into place, so 4D never reads half a command.
        pending = self.folder / f"{role}.pending"
        pending.write_text(command)
        pending.rename(self.folder / f"{role}.command")
        self.wait(done.exists, f"{role} did not run {command}")

    def state(self):
        self.do("state")
        return json.loads((self.folder / "state.json").read_text(encoding="utf-8-sig"))

    def add_client(self):
        """A second remote client, which only edits records."""
        self._launch("other", [str(APPLICATION), str(self.folder / "ServerList.4DLink")])
        self.wait(lambda: (self.folder / "other.json").exists(), "The second client did not start", 120)

    def window(self):
        app = ax.application(self.client.pid)
        return next((w for w in app.read("AXWindows") or [] if w.read("AXTitle") == TITLE), None)

    def start_log(self):
        self.do("log1", "server")

    def stop_log(self):
        """The requests and client processes 4D Server logged since start_log()."""
        self.do("log0", "server")
        time.sleep(1)
        return requests(self.fixture / "Logs")


def requests(folder):
    """What 4D Server's newest request log holds: how many requests it answered, and how many
    processes the client started, in all and to read a list's rows. An unchanged form is checked
    every 30 seconds: `checks` counts those, `maxPerCheck` is the most requests one of them made,
    and `betweenChecks` counts every request that belongs to none."""
    def newest(pattern):
        paths = sorted(folder.glob(pattern), key=lambda path: path.stat().st_mtime)
        if not paths:
            raise AssertionError(f"4D Server wrote no {pattern}")
        return [line.split("\t") for line in paths[-1].read_text(errors="replace").splitlines()]

    # INFO rows describe the connection; every other numbered row is a request.
    answered = [r for r in newest("4DRequestsLogServer_*.txt") if len(r) > 5 and r[0].isdigit() and "INFO" not in r[3]]
    processes = [r[7].strip('"') for r in newest("4DRequestsLog_ProcessInfoServer_*.txt") if len(r) > 7 and r[0].isdigit()]
    times = [datetime.fromisoformat(row[1]) for row in answered]
    # A check's requests come within a second; the next check starts at least 30 seconds later.
    checks, between = [], 0
    for at in times:
        since = (at - checks[-1][0]).total_seconds() if checks else None
        if since is None or since >= 29:
            checks.append([at, 1])
        elif since <= 3:
            checks[-1][1] += 1
        else:
            between += 1
    kinds = {}
    for row in answered:
        name = f"{row[3].strip(chr(39))} {row[5]}"
        kinds[name] = kinds.get(name, 0) + 1
    return {"requests": len(answered), "checks": len(checks), "maxPerCheck": max((n for _, n in checks), default=0),
            "betweenChecks": between, "processes": len(processes), "listReads": processes.count(READ_PROCESS), "kinds": kinds}


def measure(server, fixture, project, *, seconds=180, compiled=True, intel=False):
    """What an idle list on 4D Server's records costs, dormant and then after a client has read the
    whole window: 4D Server's own count of requests and of the processes started to read the list."""
    from measure_cost import cpu_seconds, wake_read
    report = {"rows": ROWS, "seconds": seconds, "compiled": compiled, "intel": intel}
    for name in ("dormant", "active"):
        with ServerList(server, fixture, project, compiled=compiled, intel=intel) as run:
            ax.application(run.client.pid).set_boolean("AXFrontmost", True)
            result = wake_read(run.client.pid) if name == "active" else {}
            status = run.state()["status"]
            # A bridge that never woke, or woke in the dormant run, measures nothing.
            if (("; active;" in status) or status.endswith("; active")) != (name == "active"):
                raise AssertionError(f"The bridge was not {name}: {status[-80:]}")
            time.sleep(15)  # The wake's reads, and this command's, are over.
            run.start_log()
            before, began = cpu_seconds(run.client.pid), time.monotonic()
            time.sleep(seconds)
            result["cpuPercent"] = round(100 * (cpu_seconds(run.client.pid) - before) / (time.monotonic() - began), 1)
            result.update(run.stop_log())
            report[name] = result
    report["extraRequests"] = report["active"]["requests"] - report["dormant"]["requests"]
    return report
