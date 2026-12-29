#!/usr/bin/env python3
"""A list on 4D Server's records stays current without rereading them while nothing changes.

Runs a local 4D Server and two remote clients on synthetic data, and reads the first client's list
as an accessibility client. Checks that sorting, highlighting a row, editing a record on this client
and editing one on the other client all reach the accessibility tree, and what an idle list costs.

    python3 test_server_list_fixture.py --server /path/to/4D\\ Server.app --run [--compiled] [--intel]
"""
import argparse
import json
from pathlib import Path
import sys
import time

from build_component import BUILD, PACKAGE, ROOT, verify_package
import server_list_fixture as fixture

sys.path.insert(0, str(ROOT / "tests"))
import mac_ax as ax
from measure_cost import children, find_role, wake_read


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--server", type=Path, required=True)
    parser.add_argument("--run", action="store_true")
    parser.add_argument("--compiled", action="store_true")
    parser.add_argument("--intel", action="store_true", help="Run 4D under Rosetta")
    parser.add_argument("--idle", type=float, default=60, help="Seconds of the idle check")
    args = parser.parse_args()
    if not args.run or not ax.trusted():
        parser.error("--run and Accessibility permission are required")
    verify_package(PACKAGE)
    server = args.server.expanduser().resolve()
    prepared = fixture.prepare(server, "server-list-test")
    checks, report = [], {"passed": False, "compiled": args.compiled, "architecture": "x86_64" if args.intel else "arm64"}
    report["checks"] = checks

    def check(ok, message, **detail):
        checks.append({"name": message, "passed": bool(ok), **detail})
        print(("PASS: " if ok else "FAIL: ") + message + (f" {json.dumps(detail)}" if detail else ""), flush=True)

    with fixture.ServerList(server, *prepared, compiled=args.compiled, intel=args.intel) as run:
        run.add_client()
        ax.application(run.client.pid).set_boolean("AXFrontmost", True)
        wake_read(run.client.pid)
        report["status"] = run.state()["status"]
        window = run.window()

        def table():
            return find_role(window, "AXTable")

        def text(row, column=1):
            """One read of a cell, as a client makes it."""
            cell = table().cell(column, row)
            content = (cell.read("AXChildren") or [cell])[0] if cell is not None else None
            return content.read("AXValue") if content is not None else None

        def reaches(read, expected, timeout, every=0.2):
            began = time.monotonic()
            while time.monotonic() - began < timeout:
                if read() == expected:
                    return round(time.monotonic() - began, 2)
                time.sleep(every)
            return None

        def became(name, read, expected, timeout=10, **options):
            took = reaches(read, expected, timeout, **options)
            check(took is not None, name, seconds=took, **({} if took is not None else {"found": read()}))

        def selected():
            return [r.read("AXIndex") for r in table().read("AXSelectedRows") or []]

        became("the list's first record is readable", lambda: text(0), "Record 0001")
        check(table().count("AXRows") == fixture.ROWS, "every record is a row")

        # Settle first, so that nothing but the change itself is under way.
        def settle():
            time.sleep(3)

        settle()
        run.do("select:3")
        became("highlighting a row reaches the tree", selected, [2])
        settle()
        run.do("select:5")
        became("highlighting another row, the same number of them, reaches the tree", selected, [4])

        settle()
        run.do("edit:2=Edited here")
        became("a record this client edits reaches the tree", lambda: text(1), "Edited here")
        settle()
        run.do("save:4=Edited in another process")
        became("a record another process of this client edits reaches the tree", lambda: text(3), "Edited in another process")
        settle()
        run.do("save:6=Edited elsewhere", "other")
        became("a record another client edits reaches a client that asks", lambda: text(5), "Edited elsewhere")
        settle()
        run.do("save:400=Edited offscreen", "other")
        became("an offscreen record another client edits reaches a client that asks", lambda: text(399), "Edited offscreen")

        settle()
        run.do("sort")
        became("sorting reaches the tree", lambda: text(0), "Record 0500")
        became("an edited record keeps its value after the sort", lambda: text(498), "Edited here")
        # 4D itself decides whether a sort keeps the highlight set: the tree must agree with it.
        highlighted = run.state()["highlighted"]
        became("the highlight after a sort is 4D's own", lambda: len(selected()), highlighted)
        settle()
        run.do("select:7")
        became("highlighting a row of the sorted list reaches the tree", selected, [6])
        settle()
        run.do("filter:20")
        became("showing fewer records reaches the tree", lambda: table().count("AXRows"), 20)
        became("the first of fewer records is readable", lambda: text(1), "Edited here")

        # With no client asking, only the periodic check can find another client's edit: a single
        # read afterwards shows the value the plugin already holds.
        settle()
        run.do("save:8=Edited unasked", "other")
        time.sleep(40)
        found = text(7)
        check(found == "Edited unasked", "the check every 30 seconds finds another client's edit with no client asking", found=found)

        time.sleep(5)
        state = run.state()
        check(state["record"] <= 0 or state["selected"] == 1, "reading never loads the form's record", state={k: v for k, v in state.items() if k != "status"})
        run.start_log()
        time.sleep(args.idle)
        idle = run.stop_log()
        report["idle"] = {"seconds": args.idle, **idle}
        allowed = int(args.idle // 30) + 1
        check(idle["listReads"] == 0 and idle["checks"] <= allowed and idle["maxPerCheck"] <= 9 and idle["betweenChecks"] == 0, f"an idle list is not read again, and only the check every 30 seconds asks the server ({allowed})", **idle)

        # The list's own selection still holds a record another client deleted. Whatever 4D makes
        # of it, the reads stay bounded and the list recovers with its next selection.
        run.do("delete:9", "other")
        run.start_log()
        text(0)
        time.sleep(30)
        deleted = run.stop_log()
        check(deleted["listReads"] <= 8, "a record deleted elsewhere does not start endless reads", listReads=deleted["listReads"])
        run.do("filter:20")
        became("the list recovers once it no longer holds the deleted record", lambda: table().count("AXRows"), 19)
        became("a record after the deleted one is readable", lambda: text(8), "Record 0010")
    report["passed"] = all(c["passed"] for c in checks)
    (BUILD / "server-list-report.json").write_text(json.dumps(report, indent=2) + "\n")
    print(("PASS: " if report["passed"] else "FAIL: ") + f"{sum(c['passed'] for c in checks)} of {len(checks)} server list checks")
    return 0 if report["passed"] else 1


if __name__ == "__main__":
    sys.exit(main())
