#!/usr/bin/env python3
"""Regression runner for the AXI4 memory slave with CDC bridge.

Runs tb_top once per seed. Each run uses a different seed and one of the mem_clk
periods in turn, so every clock ratio is covered by several seeds.
For each run it checks the log, collects the numbers, and records coverage samples.
At the end it merges coverage across all runs (coverage replay) and writes a report.

Usage (from the sim/ directory, after `source ~/xcelium_env.sh`):
    python3 regress.py                    # 21 seeds starting at 1
    python3 regress.py --seeds 35 --start 100
    python3 regress.py --legal-only       # pass +LEGAL_ONLY to every run
"""

import argparse
import os
import re
import shutil
import subprocess
import sys
import time

# mem_clk periods in ns; clk is fixed at 10 ns. 4:1 down to 1:4, with two non-integer ratios.
DEFAULT_PERIODS = [2.5, 5.0, 7.0, 10.0, 13.0, 20.0, 40.0]

OUT_DIR = "regress_out"

XRUN_BASE = ["xrun", "-sv", "-access", "+r", "-coverage", "functional", "-covoverwrite"]


# ----------------------------------------------------------------------------
# Log parsing
# ----------------------------------------------------------------------------
def parse_log(text):
    """Pull the numbers out of one tb_top log. Missing values stay None."""
    r = {
        "passed_line": "ALL TESTS PASSED" in text,
        "finished":    "Simulation complete via $finish" in text,
        "tool_errors": len(re.findall(r"^\S*\s*\*[EF],", text, re.MULTILINE)),
        "timeout":     "TIMEOUT" in text,
        "writes": None, "reads": None,
        "sb_checks": None, "sb_errors": None,
        "sva_fails": None,
        "tb_checks": None, "tb_errors": None,
        "cov_txn": None, "cov_strb": None,
        "wr_tput": None, "b_latency": None,
        "rd_latency": None, "rd_tput": None,
        "core_rd_latency": None, "core_rd_tput": None,
    }
    m = re.search(r"transactions: (\d+) writes, (\d+) reads", text)
    if m:
        r["writes"], r["reads"] = int(m.group(1)), int(m.group(2))
    m = re.search(r"scoreboard: (\d+) checks, (\d+) errors", text)
    if m:
        r["sb_checks"], r["sb_errors"] = int(m.group(1)), int(m.group(2))
    m = re.search(r"assertions: (\d+) failures", text)
    if m:
        r["sva_fails"] = int(m.group(1))
    m = re.search(r"^(\d+) checks, (\d+) errors", text, re.MULTILINE)
    if m:
        r["tb_checks"], r["tb_errors"] = int(m.group(1)), int(m.group(2))
    m = re.search(r"transactions ([\d.]+)%, byte strobes ([\d.]+)%", text)
    if m:
        r["cov_txn"], r["cov_strb"] = float(m.group(1)), float(m.group(2))
    m = re.search(r"write: ([\d.]+) W beats per clk cycle, BVALID (-?\d+) clk cycles", text)
    if m:
        r["wr_tput"], r["b_latency"] = float(m.group(1)), int(m.group(2))
    m = re.search(r"read : first RVALID (-?\d+) clk cycles after the AR handshake, ([\d.]+) R beats", text)
    if m:
        r["rd_latency"], r["rd_tput"] = int(m.group(1)), float(m.group(2))
    m = re.search(r"slave alone .*first RVALID (-?\d+) mem_clk cycles after AR, ([\d.]+) R beats", text)
    if m:
        r["core_rd_latency"], r["core_rd_tput"] = int(m.group(1)), float(m.group(2))
    return r


def run_passed(r):
    """A run passes only if every check agrees, not just the final message."""
    return (r["passed_line"] and r["finished"] and not r["timeout"]
            and r["tool_errors"] == 0
            and r["sb_errors"] == 0 and r["sva_fails"] == 0 and r["tb_errors"] == 0)


def parse_coverage_report(text):
    """Return the cov.report() block (the lines after 'functional coverage:') as text."""
    m = re.search(r"(functional coverage:.*?master timing[^\n]*)", text, re.DOTALL)
    return m.group(1) if m else None


# ----------------------------------------------------------------------------
# Running
# ----------------------------------------------------------------------------
def run_cmd(cmd, log_path):
    """Run one xrun command; its own output goes to log_path via -l."""
    start = time.time()
    with open(os.devnull, "w") as devnull:
        rc = subprocess.call(cmd + ["-l", log_path], stdout=devnull, stderr=subprocess.STDOUT)
    return rc, time.time() - start


def sim_command(seed, period, record_path, legal_only):
    cmd = XRUN_BASE + ["-f", "files.f", "-top", "tb_top",
                       "-svseed", str(seed),
                       "+MEM_PERIOD=%s" % period,
                       "+COV_RECORD=%s" % record_path]
    if legal_only:
        cmd.append("+LEGAL_ONLY")
    return cmd


def replay(record_path, log_path):
    """Merge coverage by replaying records into one axi_cov; returns the report text."""
    cmd = XRUN_BASE + ["-f", "replay.f", "-top", "cov_replay", "+COV_IN=%s" % record_path]
    run_cmd(cmd, log_path)
    with open(log_path) as f:
        text = f.read()
    m = re.search(r"replayed (\d+) transaction samples", text)
    n = int(m.group(1)) if m else None
    return parse_coverage_report(text), n


def fmt(v, spec="{}"):
    return "-" if v is None else spec.format(v)


# ----------------------------------------------------------------------------
# Main
# ----------------------------------------------------------------------------
def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--seeds", type=int, default=21, help="number of runs (one seed each)")
    ap.add_argument("--start", type=int, default=1, help="first seed")
    ap.add_argument("--periods", type=float, nargs="+", default=DEFAULT_PERIODS,
                    help="mem_clk periods in ns, used in turn")
    ap.add_argument("--legal-only", action="store_true", help="pass +LEGAL_ONLY to every run")
    args = ap.parse_args()

    if shutil.which("xrun") is None:
        sys.exit("xrun not found: run `source ~/xcelium_env.sh` first")
    if not os.path.isfile("files.f"):
        sys.exit("run this script from the sim/ directory")

    log_dir = os.path.join(OUT_DIR, "logs")
    rec_dir = os.path.join(OUT_DIR, "cov_records")
    shutil.rmtree(OUT_DIR, ignore_errors=True)
    os.makedirs(log_dir)
    os.makedirs(rec_dir)

    runs = []
    for i in range(args.seeds):
        seed = args.start + i
        period = args.periods[i % len(args.periods)]
        name = "seed%d_mem%gns" % (seed, period)
        log_path = os.path.join(log_dir, name + ".log")
        rec_path = os.path.join(rec_dir, name + ".txt")
        cmd = sim_command(seed, period, rec_path, args.legal_only)

        rc, secs = run_cmd(cmd, log_path)
        with open(log_path) as f:
            r = parse_log(f.read())
        r.update(seed=seed, period=period, name=name, secs=secs, rc=rc, log=log_path,
                 rec=rec_path, cmd=" ".join(cmd))
        r["passed"] = run_passed(r)
        runs.append(r)
        print("[%2d/%d] seed %-5d mem_clk %5.1f ns  %-4s  %5.1fs  txns %s  coverage %s%%" %
              (i + 1, args.seeds, seed, period, "PASS" if r["passed"] else "FAIL", secs,
               fmt(None if r["writes"] is None else r["writes"] + r["reads"]), fmt(r["cov_txn"])))

    # ---------------- Coverage merge by replay ----------------
    merged_rec = os.path.join(OUT_DIR, "all_records.txt")
    with open(merged_rec, "w") as out:
        for r in runs:
            if os.path.isfile(r["rec"]):
                with open(r["rec"]) as f:
                    out.write(f.read())
    merged_report, merged_n = replay(merged_rec, os.path.join(log_dir, "replay_all.log"))

    # Self-check: replaying one run alone must reproduce that run's own coverage numbers
    check_run = runs[0]
    single_report, _ = replay(check_run["rec"], os.path.join(log_dir, "replay_check.log"))
    with open(check_run["log"]) as f:
        own_report = parse_coverage_report(f.read())
    replay_ok = single_report is not None and single_report == own_report

    # ---------------- Report ----------------
    passed = [r for r in runs if r["passed"]]
    failed = [r for r in runs if not r["passed"]]
    total_txn = sum((r["writes"] or 0) + (r["reads"] or 0) for r in runs)
    total_sb = sum(r["sb_checks"] or 0 for r in runs)
    periods_run = sorted(set(r["period"] for r in runs))

    lines = []
    lines.append("# Regression report")
    lines.append("")
    lines.append("Runs: %d, passed: %d, failed: %d" % (len(runs), len(passed), len(failed)))
    lines.append("Seeds: %d to %d" % (runs[0]["seed"], runs[-1]["seed"]))
    lines.append("mem_clk periods (clk = 10 ns): %s ns  -> %d clock ratios" %
                 (", ".join("%g" % p for p in periods_run), len(periods_run)))
    lines.append("Transactions in total: %d (scoreboard checks: %d)" % (total_txn, total_sb))
    lines.append("Assertion failures in total: %d" % sum(r["sva_fails"] or 0 for r in runs))
    lines.append("")
    lines.append("## Merged functional coverage (%s transaction samples replayed)" % fmt(merged_n))
    lines.append("")
    lines.append("```")
    lines.append(merged_report or "replay failed: see %s" % os.path.join(log_dir, "replay_all.log"))
    lines.append("```")
    lines.append("Replay self-check (seed %d alone reproduces its own coverage): %s" %
                 (check_run["seed"], "OK" if replay_ok else "MISMATCH"))
    lines.append("")
    lines.append("## Runs")
    lines.append("")
    lines.append("| seed | mem_clk ns | result | txns | sb checks | SVA fails | coverage % "
                 "| read latency clk | read beats/clk | write beats/clk | time s |")
    lines.append("|---|---|---|---|---|---|---|---|---|---|---|")
    for r in runs:
        lines.append("| %d | %g | %s | %s | %s | %s | %s | %s | %s | %s | %.1f |" % (
            r["seed"], r["period"], "PASS" if r["passed"] else "**FAIL**",
            fmt(None if r["writes"] is None else r["writes"] + r["reads"]),
            fmt(r["sb_checks"]), fmt(r["sva_fails"]), fmt(r["cov_txn"]),
            fmt(r["rd_latency"]), fmt(r["rd_tput"]), fmt(r["wr_tput"]), r["secs"]))
    if failed:
        lines.append("")
        lines.append("## Failed runs: rerun commands")
        lines.append("")
        for r in failed:
            lines.append("- seed %d (log %s):" % (r["seed"], r["log"]))
            lines.append("  `%s`" % r["cmd"])

    report = "\n".join(lines) + "\n"
    with open(os.path.join(OUT_DIR, "report.md"), "w") as f:
        f.write(report)
    print()
    print(report)
    return 0 if not failed and replay_ok else 1


if __name__ == "__main__":
    sys.exit(main())
