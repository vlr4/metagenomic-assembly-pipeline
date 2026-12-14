#!/usr/bin/env python3
"""Diagnostic report for a Snakemake SLURM run (controller log + sacct/squeue).

Runs on the cluster host (standard library only, Python >= 3.9). Written by controller.sh
every few hours and on exit; can also be run by hand:

    python3 diagnose_run.py --run-dir <run dir> [--controller-log <log>] [--out <file>]

Modes used by controller.sh for self-recovery (no report written):
    --check-hang         exit 3 if Snakemake missed a job completion (hang), else 0
    --active-jobs        print how many of the run's SLURM jobs are still queued/running (exit 1 if squeue fails)
    --completed-outputs  read output paths on stdin, print those whose SLURM job state is COMPLETED

Sections: controller state and progress, hang check, job states per rule, failed jobs (SLURM
state, memory, rule log tail, SLURM log tail), pending/running jobs with SLURM reasons, memory and
time use against requests per rule, disk. Every SLURM job submitted by the controller log is
covered, whatever its age.
"""

import argparse
import collections
import datetime as dt
import glob
import os
import re
import shutil
import subprocess
import sys

SUBMIT = re.compile(r"SLURM jobid (\d+) \(log: (\S+?/rule_(\w+?)/([^/]+)/\d+\.log)\)")
STAMP = re.compile(r"^\[(\w{3} \w{3} +\d+ \d\d:\d\d:\d\d \d{4})\]")
STEPS = re.compile(r"^(\d+) of (\d+) steps")
BAD = {"FAILED", "OUT_OF_MEMORY", "TIMEOUT", "CANCELLED", "NODE_FAIL", "PREEMPTED", "BOOT_FAIL", "DEADLINE"}
HANG_GRACE_HOURS = 1  # a job end not logged within this time = hang


def run(cmd):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=300).stdout
    except (OSError, subprocess.TimeoutExpired) as e:
        return "<%s failed: %s>" % (cmd[0], e)


def gb(s):
    m = re.fullmatch(r"([\d.]+)([KMGT]?)n?c?", s or "")
    if not m:
        return 0.0
    v = float(m.group(1))
    return v * {"K": 1 / 1024**2, "M": 1 / 1024, "G": 1, "T": 1024, "": 1 / 1024**3}[m.group(2)]


def hours(s):
    # [D-]HH:MM:SS or MM:SS
    if not s or s in ("UNLIMITED", "INVALID"):
        return 0.0
    d, _, t = s.rpartition("-")
    p = [float(x) for x in t.split(":")]
    while len(p) < 3:
        p.insert(0, 0.0)
    return (float(d) if d else 0) * 24 + p[0] + p[1] / 60 + p[2] / 3600


def tail(path, n):
    try:
        with open(path, errors="replace") as f:
            return "".join(collections.deque(f, n))
    except OSError as e:
        return "<cannot read: %s>\n" % e


def parse_log(path):
    jobs = {}  # slurm id -> (rule, wildcards, slurm log)
    rule_logs = {}  # slurm id -> rule log paths
    outputs = {}  # slurm id -> output paths
    last_ts, steps, cur_logs, cur_out = None, None, [], []
    with open(path, errors="replace") as f:
        for line in f:
            m = STAMP.match(line)
            if m:
                last_ts = dt.datetime.strptime(m.group(1), "%a %b %d %H:%M:%S %Y")
                continue
            m = STEPS.match(line)
            if m:
                steps = (int(m.group(1)), int(m.group(2)), last_ts)
                continue
            if line.startswith("    output: "):
                cur_out = [x.strip() for x in line[12:].split(",") if x.strip()]
                continue
            if line.startswith("    log: "):
                cur_logs = [x.strip() for x in line[9:].split(",") if "slurm_logs" not in x]
                continue
            m = SUBMIT.search(line)
            if m:
                jobs[m.group(1)] = (m.group(3), m.group(4), m.group(2))
                rule_logs[m.group(1)] = cur_logs
                outputs[m.group(1)] = cur_out
    return jobs, rule_logs, outputs, last_ts, steps


def sacct(ids):
    rows = {}
    ids = list(ids)
    wanted = set(ids)
    for i in range(0, len(ids), 200):
        out = run(["sacct", "-n", "-P", "-j", ",".join(ids[i : i + 200]),
                   "-o", "JobID,State,ExitCode,Elapsed,Timelimit,ReqMem,MaxRSS,Partition,Start,End,NodeList"])
        for line in out.splitlines():
            f = line.split("|")
            if len(f) < 11:
                continue
            jid, step = f[0].split(".")[0], "." in f[0]
            if jid not in wanted:
                continue
            r = rows.setdefault(jid, {"rss": 0.0})
            if step:
                r["rss"] = max(r["rss"], gb(f[6]))
            else:
                r.update(state=f[1].split()[0], exit=f[2], elapsed=f[3], limit=f[4], req=f[5],
                         part=f[7], start=f[8], end=f[9], node=f[10])
    return rows


def missed_ends(acct, last_ts, now):
    # Jobs that ended after the last log line, more than HANG_GRACE_HOURS ago: Snakemake should
    # have logged their completion by then.
    out = []
    for j, r in acct.items():
        if r.get("end", "Unknown") in ("Unknown", "None", ""):
            continue
        end = dt.datetime.fromisoformat(r["end"])
        if end > last_ts and (now - end).total_seconds() > 3600 * HANG_GRACE_HOURS:
            out.append(j)
    return sorted(out, key=lambda j: acct[j]["end"])


def active_jobs(jobs):
    q = run(["squeue", "-h", "-u", os.environ.get("USER", ""), "-o", "%i"])
    if q.startswith("<"):
        return None
    return sum(1 for l in q.split() if l.split("_")[0] in jobs)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--run-dir", required=True)
    ap.add_argument("--controller-log", help="default: newest controller_*.log in the run dir")
    ap.add_argument("--out", help="default: <run dir>/diag/diag_<time>.txt")
    mode = ap.add_mutually_exclusive_group()
    mode.add_argument("--check-hang", action="store_true")
    mode.add_argument("--active-jobs", action="store_true")
    mode.add_argument("--completed-outputs", action="store_true")
    args = ap.parse_args()

    run_dir = os.path.abspath(args.run_dir)
    log = args.controller_log or max(glob.glob(os.path.join(run_dir, "controller_*.log")),
                                     key=os.path.getmtime, default=None)
    now = dt.datetime.now()
    if args.check_hang or args.active_jobs or args.completed_outputs:
        if not log:
            sys.exit(1)
        jobs, _, outputs, last_ts, _ = parse_log(log)
        if args.check_hang:
            sys.exit(3 if last_ts and missed_ends(sacct(jobs), last_ts, now) else 0)
        if args.active_jobs:
            n = active_jobs(jobs)
            if n is None:
                sys.exit(1)
            print(n)
            sys.exit(0)
        acct = sacct(jobs)
        done = {o for j, outs in outputs.items() if acct.get(j, {}).get("state") == "COMPLETED" for o in outs}
        for line in sys.stdin:
            if line.strip() in done:
                print(line.strip())
        sys.exit(0)
    out = args.out or os.path.join(run_dir, "diag", "diag_%s.txt" % now.strftime("%Y%m%dT%H%M%S"))
    os.makedirs(os.path.dirname(out), exist_ok=True)
    w = []
    p = w.append

    p("# Run diagnostics %s\nrun dir: %s\ncontroller log: %s\n" % (now.isoformat(timespec="seconds"), run_dir, log))
    if not log:
        p("no controller_*.log found\n")
        return write(out, w)
    jobs, rule_logs, _, last_ts, steps = parse_log(log)
    ctrl = re.search(r"controller_(\d+)\.log", log)

    p("\n== Controller")
    if ctrl:
        p(run(["sacct", "-n", "-X", "-j", ctrl.group(1), "-o", "JobID,State,Elapsed,Timelimit,ExitCode"]).rstrip())
    if steps:
        p("progress: %d of %d steps (%.0f%%), at %s" % (steps[0], steps[1], 100 * steps[0] / steps[1], steps[2]))
    p("last log timestamp: %s (%.1f h ago)" % (last_ts, (now - last_ts).total_seconds() / 3600 if last_ts else -1))
    p("last log lines:\n" + tail(log, 8).rstrip())

    acct = sacct(jobs)

    p("\n== Hang check")
    if last_ts:
        after = missed_ends(acct, last_ts, now)
        silent = (now - last_ts).total_seconds() / 3600
        if after:
            p("HANG SUSPECTED: log silent %.1f h, but %d job(s) ended after its last line more than %d h ago "
              "(e.g. %s %s, ended %s). Snakemake is not seeing job completions. controller.sh recovers "
              "automatically (see 'controller:' lines in the controller log)." % (
                  silent, len(after), HANG_GRACE_HOURS, jobs[after[0]][0], jobs[after[0]][1], acct[after[0]]["end"]))
        else:
            p("ok: every job end was logged within %d h" % HANG_GRACE_HOURS)

    p("\n== Job states per rule (latest SLURM job of each rule/wildcards)")
    latest = {}
    for j, (rule, wc, _) in jobs.items():
        if (rule, wc) not in latest or int(j) > int(latest[(rule, wc)]):
            latest[(rule, wc)] = j
    by_rule = collections.defaultdict(collections.Counter)
    for (rule, wc), j in latest.items():
        by_rule[rule][acct.get(j, {}).get("state", "NO_SACCT")] += 1
    for rule in sorted(by_rule):
        p("%-20s %s" % (rule, ", ".join("%s %d" % kv for kv in sorted(by_rule[rule].items()))))
    retried = [k for k in latest if sum(1 for v in jobs.values() if v[:2] == k) > 1]
    if retried:
        p("retried (more than one SLURM job): " + ", ".join("%s/%s" % k for k in sorted(retried)))

    p("\n== Failed SLURM jobs (all attempts)")
    failed = [j for j in sorted(jobs, key=int) if acct.get(j, {}).get("state") in BAD]
    if not failed:
        p("none")
    for j in failed:
        rule, wc, slog = jobs[j]
        r = acct[j]
        p("\n--- %s %s  slurm %s  %s exit %s  partition %s  node %s" % (rule, wc, j, r["state"], r["exit"], r["part"], r["node"]))
        p("elapsed %s of %s; memory max %.1f GB of %s requested" % (r["elapsed"], r["limit"], r["rss"], r["req"]))
        if r["state"] == "OUT_OF_MEMORY" or (gb(r["req"]) and r["rss"] > 0.9 * gb(r["req"])):
            p("-> memory: raise resources.%s.mem_mb (retries already scale it per attempt)" % rule)
        if r["state"] == "TIMEOUT":
            p("-> time: raise resources.%s.runtime or use a partition with a longer limit" % rule)
        for rl in rule_logs.get(j, []):
            p("rule log %s (last 30 lines):\n%s" % (rl, tail(os.path.join(run_dir, rl), 30).rstrip()))
        p("slurm log %s (last 15 lines):\n%s" % (slog, tail(slog if os.path.isabs(slog) else os.path.join(run_dir, slog), 15).rstrip()))

    p("\n== Pending / running jobs (squeue)")
    q = run(["squeue", "-h", "-j", ",".join(jobs) or "0", "-o", "%i|%T|%P|%M|%l|%m|%R"]) if jobs else ""
    rows = [l.split("|") for l in q.splitlines() if l.count("|") == 6]
    if not rows:
        p("none" if not q.startswith("<") else q)
    reasons = collections.Counter()
    for f in rows:
        rule, wc, _ = jobs.get(f[0], ("?", "?", ""))
        p("%-10s %-18s %-28s %-8s %-7s %10s/%-10s mem %-7s %s" % (f[0], rule, wc, f[1], f[2], f[3], f[4], f[5], f[6]))
        if f[1] == "PENDING":
            reasons[f[6]] += 1
    if reasons:
        p("pending reasons: " + ", ".join("%s x%d" % kv for kv in reasons.most_common())
          + "  (QOSMax*PerUser / AssocGrp* = per-user caps; Resources/Priority = queue)")

    p("\n== Use against requests per rule (finished jobs)")
    p("%-20s %4s %10s %10s %8s %8s %8s" % ("rule", "n", "maxRSS GB", "req GB", "mem %", "max h", "time %"))
    use = collections.defaultdict(list)
    for j, (rule, wc, _) in jobs.items():
        r = acct.get(j, {})
        if r.get("state") in {"COMPLETED"} | BAD and r.get("rss"):
            use[rule].append((r["rss"], gb(r["req"]), hours(r["elapsed"]), hours(r["limit"])))
    for rule in sorted(use):
        v = use[rule]
        mr = max(v, key=lambda x: x[0] / x[1] if x[1] else 0)
        mt = max(v, key=lambda x: x[2] / x[3] if x[3] else 0)
        flag = "  <- near limit" if (mr[1] and mr[0] > 0.8 * mr[1]) or (mt[3] and mt[2] > 0.8 * mt[3]) else ""
        p("%-20s %4d %10.1f %10.1f %7.0f%% %8.1f %7.0f%%%s" % (
            rule, len(v), max(x[0] for x in v), mr[1], 100 * mr[0] / mr[1] if mr[1] else 0,
            max(x[2] for x in v), 100 * mt[2] / mt[3] if mt[3] else 0, flag))

    p("\n== Disk")
    du = shutil.disk_usage(run_dir)
    p("filesystem of run dir: %.0f TB total, %.0f TB free (%.0f%% used)" % (du.total / 1e12, du.free / 1e12, 100 * (du.total - du.free) / du.total))
    write(out, w)


def write(out, w):
    with open(out, "w") as f:
        f.write("\n".join(w) + "\n")
    latest = os.path.join(os.path.dirname(out), "latest.txt")
    with open(latest, "w") as f:
        f.write("\n".join(w) + "\n")
    print(out)


if __name__ == "__main__":
    main()
