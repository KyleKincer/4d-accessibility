#!/usr/bin/env python3
"""Structural checks that a large automatic grid stays cheap to describe and to read.

0.42.0 described an unconfigured 2,000-row list box by running 4D commands and building
collections for every row on every scroll, and served two page reads per poll, so a client took
minutes to read it whole. measure_cost.py measures that on a Mac with 4D; these checks read the
canonical host methods and run anywhere in a second, so the same mistakes fail at once.

Each check names the invariant it protects. Change a check only with a measured reason."""
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
METHODS = ROOT / "host/OptionalMethods"


def source(name):
    return (METHODS / f"{name}.4dm").read_text()


def code(text):
    """The method without comments, so a check cannot pass on a comment."""
    return "\n".join(line for line in text.splitlines() if not line.lstrip().startswith("//"))


def block(text, opener):
    """The lines of the 4D loop or condition that starts at `opener`, up to its matching end."""
    lines = text.splitlines()
    start = next((i for i, line in enumerate(lines) if line.strip().startswith(opener)), None)
    if start is None:
        return ""
    depth = 0
    for i in range(start, len(lines)):
        word = lines[i].strip().split("(")[0].split(" ")[0]
        if word in ("For", "For each", "While", "If", "Case", "Repeat") or lines[i].strip().startswith(("For each", "Case of")):
            depth += 1
        elif lines[i].strip().startswith(("End for", "End while", "End if", "End case", "Until")):
            depth -= 1
            if depth == 0:
                return "\n".join(lines[start:i + 1])
    raise AssertionError(f"Unclosed block: {opener}")


failures = []


def check(condition, message):
    if not condition:
        failures.append(message)


grids = code(source("AXB_Grids"))
check(re.search(r"Not\(\$wasConfigured\) & \(\$lbRows>2000\)", grids),
      "Automatic list box grids keep their 2,000-row limit: lowering it hides 201-2,000-row list boxes")

loop = grids.split("For ($position; 1; Size of array($objects))", 1)[1]
check(loop.index("($type#Object type listbox)") < loop.index("OBJECT Get visible(*; $name)"),
      "Grid discovery reads visibility only for objects whose type can be a grid, not for every object of the form")

poll = code(source("AXB_GridPoll"))
check(not re.search(r"For \(\$i; 1; [0-9]+\)", poll),
      "Grid page reads have no fixed number per poll: a whole-grid read must not take minutes")
check("While (($context.gridQueue.length>0) & ((Milliseconds-$started)<" in poll,
      "Grid page reads are bounded by time per poll, so the form's process stays responsive")
check("$room:=32-$context.gridPages.length" in poll and "($queries.length<$room)" in poll,
      "One exchange carries at most 32 pages across all grids, the plugin's limit")
items = code(source("AXB_GridItems"))
check("For ($row; 0; $source.length-1)\n" in items, "Every position is compared, so any reorder in place retires the generation")
check("$queries.push($entry.query)" in poll and '"requests"; $queries' in poll,
      "One grid read serves all that grid's queued pages against a single description")
again = poll.split("$token.again:=")[1].splitlines()[0]
check("$context.gridQueue.length>0" in again and "$context.gridPages.length>0" in again,
      "Pages left over, and pages read but not yet sent, ask for the next poll at once rather than waiting for a client to ask again")

check('"fresh"; $context.fresh=True' in poll and "$context.fresh:=True" in code(source("AXB_FormExchange")),
      "Page reads in the callback that just described the form reuse that description")
check("$request.fresh=True" in code(source("AXB_View")), "A fresh page read does not describe the grid again")

pages = code(source("AXB_GridReadPages"))
check("continue\n End if\n $rows:=New collection" in pages,
      "A page outside the grid skips only itself, not the pages read with it")

listbox = code(source("AXB_GridListbox"))
flat = block(listbox.split("If (Not($grouped))", 1)[-1], "For ($row; 1; $rowLimit)")
for forbidden in ("LISTBOX GET CELL COORDINATES", "New collection", "AXB_KeyIndex", "OBJECT Get", "LISTBOX Get"):
    check(forbidden not in flat, f"The per-row loop of a flat list box's description calls no {forbidden}")
check("OB Is defined($known; $key)" in flat and "If (Not($positionalRows))" in flat,
      "Only application keys are checked for duplicates; positional keys are unique by construction")
check("$rows:=$allKeys" in listbox and "AXB_GridPositions($state; \"index:\"" in listbox and "$binding.selected.indexOf(True; $row+1)" in listbox,
      "A positional grid with every row shown reuses its cached keys and positions and visits only selected rows")
check("$node.grid.rowCount:=$rows.length" in listbox,
      "A positional grid is published with its row count, not every key")
check("AXB_GridRowLayout(" in listbox, "Row geometry comes from AXB_GridRowLayout, not one cell lookup per row")
check('"positional"; $rows.length' in listbox,
      "A positional grid's order state is its row count, not every row key serialized on every scroll")
check("$state.binding.items.indexOf($binding.items[$row]; $row)#$row" in listbox,
      "A positional collection grid still notices objects that moved under the same keys")

layout = code(source("AXB_GridRowLayout"))
check("$layout.uniform:=New collection($first; $height)" in layout and "lk row height array" in layout and "lk auto row height" in layout,
      "Rows of one height are laid out from a few samples; variable-height list boxes are measured row by row")
check('"uniformRows"' in listbox and "compactGridRows 1" in listbox,
      "Uniform rows go to the plugin as two numbers only when the plugin reports it understands them")

binding = code(source("AXB_GridBinding"))
check(binding.count("AXB_GridPositions(") >= 3, "Positional keys come from the cache in AXB_GridPositions")
check("$selected.indexOf($source[$row])" not in binding and "AXB_KeyIndex($selectedTextKeys" not in binding,
      "Selection is marked from the selected items, not by searching the selection once per row")
check("New collection.resize($count; False)" in binding and "$binding.selected:=$state.selectedFlags" in binding,
      "Selection flags are allocated natively, and only when the selection changed")
check("$source.slice(0)" not in binding and "AXB_GridItems(" in binding,
      "Position objects are copied only when one moved, not on every description")
fast = block(binding, 'If (($binding.positionalKeys=True) & ($metaExpression=""))')
check(fast and "\n return" in fast and "For (" not in fast and "For each" not in fast,
      "Positional keys without row metadata return before any per-row loop")

selection = code(source("AXB_SelectionSource"))
check("AXB_GridPositions($state; \"selection\"" in selection and "For each ($key; $latest.selected)" in selection,
      "A positional classic selection reuses its keys and visits only highlighted records")

check("If (($state.selectionRead=Null) & ($state.selectionStale=True))" in selection and "AXB_SelectionCurrent(" in selection
      and selection.count('New process("AXB_SelectionRead"') == 1,
      "A classic selection is read from the database only when its last read can be outdated, not on every description")
current = code(source("AXB_SelectionCurrent"))
for reason in ("$changes.action=True", "$state.selectionSignature", "DIFFERENCE("):
    check(reason in current, f"A held selection is read again on {reason}")
outdated = code(source("AXB_SelectionOutdated"))
check("$changes.verify=True" in outdated and "$changes.asked=True" in outdated and "$latest.source.refresh()" in selection,
      "The periodic check and a client's request refresh the held values without reading the list again")

positions = code(source("AXB_GridPositions"))
check("$cache.count=$count" in positions and "return $cache.value" in positions,
      "Positional keys are built once per grid and row count")

geometry = code(source("AXB_GridGeometry"))
check("OB Copy($grid)" not in geometry, "Publishing a grid copies its descriptor shallowly, not every row")
check("uniformRows" in geometry, "Publishing a grid keeps uniform rows, translated, instead of dropping them")

compiler = (METHODS / "Compiler_AXBHost.4dm").read_text()
for method in ("AXB_GridRowLayout", "AXB_GridPositions", "AXB_GridItems"):
    check(f"({method};" in compiler, f"{method} is declared for compilation")

native = (ROOT / "src/Grid.mm").read_text() + (ROOT / "src/GridNative.mm").read_text()
check("AXBExpandGridRows" in (ROOT / "src/Bridge.mm").read_text(), "The plugin expands a positional row count before validating")
check('layout[@"uniformRows"]' in native, "The plugin lays out uniform rows itself")
check("RowBatch = 16" in native and "PageLimit = 32" in native,
      "Cell values stay paged and bounded: 16 rows per page, 32 pages cached per grid")
check("compactGridRows 1" in (ROOT / "src/Plugin.mm").read_text(), "The plugin advertises compact uniform rows")

if failures:
    for failure in failures:
        print("FAIL:", failure)
    sys.exit(1)
print("PASS: grid scaling invariants")
