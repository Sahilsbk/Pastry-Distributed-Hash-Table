"""Capture complete runs and summarize routing delivery separately from ownership."""
import argparse
import csv
from pathlib import Path
import re
import statistics
import subprocess
import time

ROOT = Path(__file__).resolve().parents[1]
PHASES = {
    "normal": ("NORMAL REQUEST WORKLOAD", "NORMAL WORKLOAD RESULTS"),
    "crash": ("NODE FAILURE EXPERIMENT", "NODE CRASH TEST RESULTS"),
    "temporary": ("TEMPORARY CONNECTION FAILURE", "TEMPORARY CONNECTION FAILURE RESULTS"),
    "restored": ("Connection restored.", "AFTER CONNECTION RESTORATION RESULTS"),
    "permanent": ("PERMANENT CONNECTION FAILURE", "PERMANENT CONNECTION FAILURE RESULTS"),
}
FIELDS = ["nodes", "requests_per_node", "trial", "phase", "status",
          "requests", "delivered", "failed", "correct_destinations",
          "incorrect_destinations", "timeouts", "mean_hops", "cli_ms",
          "value_after_crash"]


def field(text, label, convert=int):
    match = re.search(r"^" + re.escape(label) + r": (\d+(?:\.\d+)?)", text, re.M)
    if not match:
        raise ValueError("Missing field: " + label)
    return convert(match.group(1))


def nearest(key, live):
    return min(live, key=lambda n: (min(abs(key - n), 65536 - abs(key - n)), n))


def parse_run(log, trial=1, cli_ms=""):
    nodes = field(log, "Number of nodes")
    req = field(log, "Requests per node")
    rows = []
    recovery = ("not_found" if "VALUE NOT RECOVERED:" in log else
                "recovered" if "VALUE RECOVERED:" in log else "unknown")
    for phase, (start, end) in PHASES.items():
        before, sep, after = log.partition(end)
        if not sep or start not in before:
            raise ValueError("Missing phase: " + phase)
        section = before.rsplit(start, 1)[1]
        block = after.split("------------------------------------", 2)[1]
        delivered = field(block, "Successful")
        routes = re.findall(r"^Peer (\d+) -> Key (\d+) -> Peer (\d+) \| Hops: (\d+)$", section, re.M)
        if len(routes) != delivered:
            raise ValueError("Route count mismatch: " + phase)
        live = [n for n in range(1, nodes + 1) if phase == "normal" or n != 3]
        correct = sum(int(dest) == nearest(int(key), live) for _, key, dest, _ in routes)
        rows.append(dict(nodes=nodes, requests_per_node=req, trial=trial, phase=phase,
                         status="complete", requests=field(block, "Requests"),
                         delivered=delivered, failed=field(block, "Failed"),
                         correct_destinations=correct, incorrect_destinations=delivered-correct,
                         timeouts="", mean_hops=field(block, "Average hops per successful request", float),
                         cli_ms=cli_ms, value_after_crash=recovery if phase == "crash" else ""))
    block = log.split("ROUTING VALIDATION RESULTS", 1)[1].split("------------------------------------", 2)[1]
    good = field(block, "Correct destinations")
    wrong = field(block, "Incorrect destinations")
    timeout = field(block, "Timeouts")
    rows.insert(1, dict(nodes=nodes, requests_per_node=req, trial=trial, phase="validation",
                        status="complete", requests=field(block, "Total tests"),
                        delivered="", failed="", correct_destinations=good,
                        incorrect_destinations=wrong, timeouts=timeout,
                        mean_hops=field(block, "Average hops for correct routes", float),
                        cli_ms=cli_ms, value_after_crash=""))
    return rows


def write_csv(path, rows, fields=FIELDS):
    with path.open("w", newline="") as file:
        writer = csv.DictWriter(file, fieldnames=fields)
        writer.writeheader()
        writer.writerows(rows)


def summarize(rows):
    out = []
    for n in sorted({r["nodes"] for r in rows}):
        for phase in ["normal", "validation", "crash", "temporary", "restored", "permanent"]:
            group = [r for r in rows if r["nodes"] == n and r["phase"] in (phase, "run")]
            complete = [r for r in group if r["status"] == "complete"]
            def total(key):
                vals = [r[key] for r in complete if r[key] != ""]
                return sum(vals) if vals else ""
            hops = [r["mean_hops"] for r in complete
                    if (r["correct_destinations"] if phase == "validation" else r["delivered"]) > 0]
            out.append(dict(nodes=n, phase=phase, trials=len(group), completed=len(complete),
                            run_errors=len(group)-len(complete), requests=total("requests"),
                            delivered=total("delivered"), failed=total("failed"),
                            correct_destinations=total("correct_destinations"),
                            incorrect_destinations=total("incorrect_destinations"),
                            timeouts=total("timeouts"),
                            median_mean_hops=statistics.median(hops) if hops else ""))
    return out


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sizes", type=int, nargs="+", default=[5, 25, 50])
    parser.add_argument("--requests", type=int, default=3)
    parser.add_argument("--trials", type=int, default=3)
    parser.add_argument("--timeout", type=float, default=90)
    parser.add_argument("--historical", action="store_true")
    args = parser.parse_args()
    if not all(3 <= n <= 65535 for n in args.sizes) or min(args.requests, args.trials, args.timeout) <= 0:
        parser.error("invalid size, requests, trials or timeout")
    rows = []
    if args.historical:
        out = ROOT / "data/historical"
        for path in sorted(out.glob("output_*_nodes.txt")):
            rows += parse_run(path.read_text())
    else:
        out = ROOT / "results"
        out.mkdir(exist_ok=True)
        for n in args.sizes:
            for trial in range(1, args.trials + 1):
                start = time.perf_counter()
                status = "complete"
                try:
                    proc = subprocess.run([str(ROOT / "pastry"), str(n), str(args.requests)],
                                          capture_output=True, text=True, timeout=args.timeout)
                    log = proc.stdout + proc.stderr
                    if proc.returncode:
                        status = "process_error"
                except subprocess.TimeoutExpired as exc:
                    log = (exc.stdout or b"").decode(errors="replace") + (exc.stderr or b"").decode(errors="replace")
                    status = "timeout"
                elapsed = round((time.perf_counter()-start)*1000, 3)
                (out / f"nodes_{n}_trial_{trial}.log").write_text(log)
                if status == "complete":
                    try:
                        rows += parse_run(log, trial, elapsed)
                    except (ValueError, IndexError):
                        status = "parse_error"
                if status != "complete":
                    row = dict.fromkeys(FIELDS, "")
                    row.update(nodes=n, requests_per_node=args.requests, trial=trial,
                               phase="run", status=status, cli_ms=elapsed)
                    rows.append(row)
                print(f"nodes={n} trial={trial} status={status} cli_ms={elapsed}", flush=True)
    write_csv(out / "routing_runs.csv", rows)
    summary = summarize(rows)
    if summary:
        write_csv(out / "routing_summary.csv", summary, list(summary[0]))
    print(f"CSV reports saved to {out.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
