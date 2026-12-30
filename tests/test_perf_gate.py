#!/usr/bin/env python3
"""Test the performance gate's budget judging and receipt matching, without 4D."""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "ci"))
import perf_gate  # noqa: E402

failures = []


def check(condition, message):
    if not condition:
        failures.append(message)


budget = json.loads((ROOT / "performance-budget.json").read_text())
check(budget.get("minimumRuns", 0) >= 3, "The budget is judged on the median of at least three runs")
modes = budget["modes"]
for required in ("dormant-dropin", "active-dropin", "active-area"):
    check(required in modes, f"The budget covers {required}")
check(any(not m["wake"] for m in modes.values()) and any(m["wake"] and m["variant"] == "dropin" for m in modes.values())
      and any(m["wake"] and m["variant"] == "area" for m in modes.values()), "Dormant, active drop-in and active area modes are budgeted")
server_list = modes.get("active-server-list", {"limits": {}})
check(server_list.get("seconds", 0) >= 180, "The idle server list is watched for at least three minutes")
for metric in ("server.dormant.listReads", "server.active.listReads", "server.active.maxPerCheck", "server.active.betweenChecks"):
    check("max" in server_list["limits"].get(metric, {}), f"The idle server list budgets {metric}")
check(server_list["limits"].get("server.active.checks", {}).get("min", 0) >= 5, "The periodic check still runs, so another client's edit is found")
check(server_list["limits"].get("server.active.wakeElements", {}).get("min", 0) >= 3000, "The idle server list stays exposed as a grid")
for name, mode in modes.items():
    if mode["variant"] == "server-list":
        continue
    for metric in ("phases.quiet.cpuPercent", "phases.scroll.cpuPercent", "phases.scroll.over100Ms", "phases.scroll.maxMs", "phases.scroll.rssMB"):
        check(metric in mode["limits"], f"{name} budgets {metric}")
    if mode["wake"]:
        for metric in ("phases.quiet.wakeSeconds", "phases.quiet.fullReadSeconds", "latency.attributeReadMs", "latency.pressMs", "latency.pressErrors", "latency.offscreenCellMs", "latency.offscreenCellCorrect"):
            check(metric in mode["limits"], f"{name} budgets {metric}")
        check(mode["limits"].get("phases.quiet.wakeElements", {}).get("min", 0) > 12000,
              f"{name} requires the 2,000-row list box to stay exposed as a grid")
        check(mode["limits"].get("latency.gridRows", {}).get("min") == 2000, f"{name} requires all 2,000 rows")

report = {"phases": {"scroll": {"cpuPercent": 30.0, "over100Ms": 1}}}
check(perf_gate.metric(report, "phases.scroll.cpuPercent") == 30.0, "metric reads a dotted path")
check(perf_gate.metric(report, "phases.idle.cpuPercent") is None, "metric reports a missing path as None")
check(perf_gate.metric({"a": True}, "a") is None, "metric ignores Booleans")
limits = {"limits": {"phases.scroll.cpuPercent": {"max": 35}, "phases.scroll.over100Ms": {"max": 2}}}
runs = [{"phases": {"scroll": {"cpuPercent": v, "over100Ms": p}}} for v, p in ((30, 0), (31, 9), (50, 1))]
passed, rows = perf_gate.judge(limits, runs)
check(passed and rows[0]["median"] == 31 and rows[1]["median"] == 1, "Judging uses the median, so one noisy run does not fail")
passed, _ = perf_gate.judge(limits, [{"phases": {"scroll": {"cpuPercent": v, "over100Ms": 0}}} for v in (36, 40, 20)])
check(not passed, "A median over its limit fails")
passed, _ = perf_gate.judge(limits, runs[:2] + [{"phases": {"scroll": {"over100Ms": 0}}}])
check(not passed, "A metric missing from any run fails")
passed, _ = perf_gate.judge({"limits": {"x": {"min": 5}}}, [{"x": 4}, {"x": 4}, {"x": 6}])
check(not passed, "A minimum is enforced")

with tempfile.TemporaryDirectory() as temporary:
    repo = Path(temporary)
    subprocess.run(["git", "init", "-q", str(repo)], check=True)
    for name in ("src/Grid.mm", "host/OptionalMethods/AXB_Grids.4dm", "measure_cost.py", "README.md"):
        (repo / name).parent.mkdir(parents=True, exist_ok=True)
        (repo / name).write_text(name + "\n")
    shutil.copy(ROOT / "performance-budget.json", repo / "performance-budget.json")
    (repo / "validation").mkdir()
    receipt = repo / "validation/performance-receipt.json"
    subprocess.run(["git", "add", "-A"], cwd=repo, check=True)
    base = perf_gate.source_hash(repo)
    def within(mode):
        """A run at exactly each limit."""
        run = {}
        for path, limit in mode["limits"].items():
            target = run
            parts = path.split(".")
            for part in parts[:-1]:
                target = target.setdefault(part, {})
            target[parts[-1]] = limit.get("max", limit.get("min"))
        return run
    full = {"passed": True, "sourceSha256": base, "budgetSha256": perf_gate.budget_hash(repo / "performance-budget.json"),
            "modes": {name: {"passed": True, "variant": mode["variant"], "wake": mode["wake"],
                             "runs": [within(mode)] * budget["minimumRuns"]} for name, mode in modes.items()}}
    receipt.write_text(json.dumps(full))
    gate = lambda: perf_gate.problems(receipt, repo, repo / "performance-budget.json")  # noqa: E731
    check(gate() == [], "A passing receipt for this source passes")
    (repo / "README.md").write_text("docs\n")
    check(gate() == [] and perf_gate.source_hash(repo) == base, "Documentation does not void a receipt")
    (repo / "src/Grid.mm").write_text("changed\n")
    check(any("source changed" in p for p in gate()), "A native source change voids the receipt")
    (repo / "src/Grid.mm").write_text("src/Grid.mm\n")
    (repo / "host/OptionalMethods/AXB_Grids.4dm").write_text("If ($lbRows>200)\n")
    check(any("source changed" in p for p in gate()), "A host method change voids the receipt")
    (repo / "host/OptionalMethods/AXB_Grids.4dm").write_text("host/OptionalMethods/AXB_Grids.4dm\n")
    (repo / "host/OptionalMethods/AXB_New.4dm").write_text("new\n")
    check(any("source changed" in p for p in gate()), "A new, untracked host method voids the receipt")
    (repo / "host/OptionalMethods/AXB_New.4dm").unlink()
    (repo / "src/Grid.mm").write_bytes(b"src/Grid.mm\r\n")
    check(gate() == [], "Line endings do not void a receipt")
    (repo / "src/Grid.mm").write_text("src/Grid.mm\n")
    data = json.loads((repo / "performance-budget.json").read_text())
    data["modes"][next(iter(modes))]["limits"]["phases.scroll.cpuPercent"]["max"] = 99
    (repo / "performance-budget.json").write_text(json.dumps(data))
    check(any("budget changed" in p for p in gate()), "Loosening the budget voids the receipt")
    shutil.copy(ROOT / "performance-budget.json", repo / "performance-budget.json")
    for change, message in ((lambda r: r.update(passed=False), "A failed receipt fails"),
                            (lambda r: r["modes"].pop(next(iter(modes))), "A receipt missing a mode fails"),
                            (lambda r: r["modes"][next(iter(modes))].update(runs=[within(modes[next(iter(modes))])]), "A receipt with too few runs fails"),
                            (lambda r: r["modes"][next(iter(modes))].update(runs=[{}] * budget["minimumRuns"]), "A receipt without measurements fails, whatever it claims"),
                            (lambda r: r["modes"][next(iter(modes))]["runs"][0]["phases"]["scroll"].update(cpuPercent=999) or r["modes"][next(iter(modes))]["runs"].__setitem__(1, r["modes"][next(iter(modes))]["runs"][0]), "Recorded runs over budget fail even when the receipt says passed"),
                            (lambda r: r["modes"][next(iter(modes))].update(wake=not r["modes"][next(iter(modes))]["wake"]), "A mode measured on another install fails")):
        bad = json.loads(json.dumps(full))
        change(bad)
        receipt.write_text(json.dumps(bad))
        check(gate() != [], message)
    receipt.unlink()
    check(any("No performance receipt" in p for p in gate()), "No receipt fails")

if failures:
    for failure in failures:
        print("FAIL:", failure)
    sys.exit(1)
print("PASS: performance gate")
