#!/usr/bin/env python3
"""Read grid cells whose source row is not an object, interpreted and compiled.

0.42.1 assigned a collection list box's source element straight into an Object
variable in AXB_GridValue. A scalar or missing element raised -20007 ("Attempting
to retype by using a pointer or a variant") in compiled applications. This test
compiles the shipped helpers in a throwaway 4D project, then reads such rows in
both modes and requires "Row is unavailable" instead of an error.
"""
import argparse
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

from build_component import BUILD, ROOT, literal, project_at, run_utility

METHODS = ("AXB_GridRow", "AXB_GridValue", "AXB_ControlValue")

BODY = r"""var $checks : Collection
var $state; $column; $cell : Object
var $i : Integer
$checks:=New collection
$column:=New object("name"; "Title"; "property"; "title")
// Rows 1-4 are not objects; row 5 is.
$state:=New object("binding"; New object("source"; New collection("Invoice.pdf"; 42; Null; New collection; New object("title"; "Packing slip"))))
For ($i; 1; 4)
 $cell:=AXB_GridValue($state; $column; $i)
 $checks.push(Not($cell.ok) & ($cell.value="Row is unavailable"))
End for
$cell:=AXB_GridValue($state; $column; 5)
$checks.push($cell.ok & ($cell.value="Packing slip"))
// Out of range, or a source the binding no longer holds.
For each ($i; New collection(0; 6; 500))
 $cell:=AXB_GridValue($state; $column; $i)
 $checks.push(Not($cell.ok) & ($cell.value="Row is unavailable"))
End for each
$state.binding.source:=Null
$checks.push(AXB_GridValue($state; $column; 1).value="Row is unavailable")
OB REMOVE($state.binding; "source")
$checks.push(AXB_GridValue($state; $column; 1).value="Row is unavailable")
$state.binding.source:=New object("not"; "a collection")
$checks.push(AXB_GridValue($state; $column; 1).value="Row is unavailable")
// A collection of scalars shown through This.value reads the element.
$state:=New object("binding"; New object("source"; New collection("Invoice.pdf"; 42)))
$checks.push(AXB_GridValue($state; New object("name"; "Value"; "property"; "value"); 1).value="Invoice.pdf")
$checks.push(AXB_GridValue($state; New object("name"; "Value"; "property"; "value"; "format"; "###"); 2).value="42")
// Custom column descriptions keyed by property need the row object too.
$state:=New object("binding"; New object("source"; New collection("Invoice.pdf"); "keyProperty"; "id"))
$cell:=AXB_GridValue($state; New object("name"; "Summary"; "value"; Formula("unexpected")); 1)
$checks.push(Not($cell.ok) & ($cell.value="Row is unavailable"))
$checks.push((AXB_GridRow(Null; 1)=Null) & (AXB_GridRow(New object; 1)=Null))
$checks.push(AXB_GridRow(New object("binding"; New object("source"; New collection(New object("id"; 7)))); 1).id=7)
$result:=New object("success"; $checks.indexOf(False)<0; "checks"; $checks; "compiled"; Is compiled mode)
"""


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--app", type=Path, default=Path("/Applications/4D/4D.app"), help="4D desktop application")
    parser.add_argument("--server", type=Path, default=Path("/Applications/4D/4D Server.app"), help="4D Server used to compile")
    args = parser.parse_args()
    BUILD.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="grid-row-", dir=BUILD) as temporary:
        driver = Path(temporary) / "driver"
        project_at(driver, "Driver")
        project = driver / "Project/Driver.4DProject"
        methods = driver / "Project/Sources/Methods"
        for name in METHODS:
            shutil.copy2(ROOT / "host/OptionalMethods" / (name + ".4dm"), methods / (name + ".4dm"))
        declarations = [
            line for line in (ROOT / "host/OptionalMethods/Compiler_AXBHost.4dm").read_text().splitlines()
            if any(f"({name};" in line for name in METHODS)
        ]
        (methods / "Compiler_AXBC.4dm").write_text("\n".join(declarations) + "\n")
        (methods / "AXBC_Run.4dm").write_text(
            'var $result : Object\nON ERR CALL("AXBC_Error")\n' + BODY
            + '\nFile("/RESOURCES/result.json").setText(JSON Stringify($result; *))\nQUIT 4D\n'
        )
        (methods / "AXBC_Error.4dm").write_text(
            'File("/RESOURCES/result.json").setText(JSON Stringify(New object("success"; False; "error"; Error; "method"; Error method; "line"; Error line; "compiled"; Is compiled mode)))\nQUIT 4D\nABORT\n'
        )
        compiler = Path(temporary) / "compiler"
        project_at(compiler, "Driver")
        server = args.server / "Contents/MacOS/4D Server"
        compiled = run_utility(
            server, compiler,
            "$result:=Compile project(File(" + literal(project)
            + '); New object("targets"; New collection("arm64_macOS_lib"); "typeInference"; "none"))',
            120,
        )
        assert compiled.get("success") and not compiled.get("errors"), compiled
        runs = []
        for mode in ("interpreted", "compiled"):
            result_file = driver / "Resources/result.json"
            result_file.unlink(missing_ok=True)
            with (Path(temporary) / f"{mode}.log").open("w") as log:
                subprocess.run([
                    "/usr/bin/arch", "-arm64", str(args.app / "Contents/MacOS/4D"),
                    "--project", str(project), "--data", str(Path(temporary) / "data.4dd"), "--create-data",
                    "--opening-mode", mode, "--skip-onstartup", "--startup-method", "AXBC_Run",
                    "--webadmin-auto-start", "false",
                ], stdout=log, stderr=log, check=True, timeout=120)
            result = json.loads(result_file.read_text(encoding="utf-8-sig"))
            assert result.get("compiled") is (mode == "compiled"), (mode, result)
            assert result.get("success"), (mode, result)
            runs.append((mode, len(result["checks"])))
    print("PASS: non-object grid rows read as unavailable: " + ", ".join(f"{m} {n} checks" for m, n in runs))


if __name__ == "__main__":
    main()
