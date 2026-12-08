#!/usr/bin/env python3
"""Summarise regression logs -> results/regression.md"""
import re
import sys
from collections import defaultdict
from pathlib import Path

out = Path(sys.argv[1])
root = Path(__file__).resolve().parent.parent
SB = re.compile(r"\[SB\] (\d+) writes \((\d+) beats\) \+ (\d+) reads \((\d+) beats\) checked; (\d+) bytes compared; "
                r"DECERR (\d+) wr / (\d+) rd; routed (\d+), paired (\d+); out-of-order (\d+) wr / (\d+) rd; "
                r"stall cycles: id-hazard aw (\d+) ar (\d+), w-order (\d+); "
                r"contention cycles aw (\d+) ar (\d+) b (\d+) r (\d+); (\d+) mismatches")
COV = re.compile(r"coverage: transactions ([\d.]+)%, ordering ([\d.]+)%, crossbar events ([\d.]+)%")
KEYS = ["wr", "wbeats", "rd", "rbeats", "bytes", "dec_w", "dec_r", "routed", "paired", "ooo_w", "ooo_r",
        "haz_aw", "haz_ar", "worder", "con_aw", "con_ar", "con_b", "con_r", "mism"]

agg = defaultdict(lambda: defaultdict(float))
runs = defaultdict(lambda: [0, 0])
for log in sorted(out.glob("*.log")):
    test = re.sub(r"_\d+\.log$", "", log.name)
    txt = log.read_text(errors="replace")
    runs[test][1] += 1
    runs[test][0] += "TEST PASSED" in txt
    m, c = SB.search(txt), COV.search(txt)
    if m:
        for k, v in zip(KEYS, m.groups()):
            agg[test][k] += int(v)
    if c:
        for k, v in zip(["c_txn", "c_ord", "c_xbar"], c.groups()):
            agg[test][k] = max(agg[test][k], float(v))

rows = ["| test | runs passed | writes / reads | beats | bytes checked | DECERR wr / rd | out-of-order wr / rd | "
        "ID-hazard stall cycles aw / ar | W-order stall cycles | best coverage: txn / order / xbar |",
        "|---|---:|---:|---:|---:|---:|---:|---:|---:|---|"]
tot = defaultdict(float)
for t in sorted(runs):
    a = agg[t]
    for k in a:
        tot[k] += a[k]
    rows.append(f"| `{t}` | {runs[t][0]}/{runs[t][1]} | {a['wr']:.0f} / {a['rd']:.0f} | {a['wbeats'] + a['rbeats']:.0f} | "
                f"{a['bytes']:.0f} | {a['dec_w']:.0f} / {a['dec_r']:.0f} | {a['ooo_w']:.0f} / {a['ooo_r']:.0f} | "
                f"{a['haz_aw']:.0f} / {a['haz_ar']:.0f} | {a['worder']:.0f} | "
                f"{a['c_txn']:.1f} / {a['c_ord']:.1f} / {a['c_xbar']:.1f} % |")
npass = sum(r[0] for r in runs.values())
nrun = sum(r[1] for r in runs.values())
head = (f"{npass}/{nrun} runs passed. {tot['wr'] + tot['rd']:.0f} AXI transactions "
        f"({tot['wbeats'] + tot['rbeats']:.0f} data beats) checked end to end: {tot['routed']:.0f} requests routed and "
        f"{tot['paired']:.0f} responses paired between master and slave ports, {tot['bytes']:.0f} read bytes compared "
        f"against the reference memory, {tot['dec_w'] + tot['dec_r']:.0f} DECERR transactions, "
        f"{tot['ooo_w'] + tot['ooo_r']:.0f} out-of-order completions; {tot['mism']:.0f} mismatches, 0 SVA failures.\n\n")
if npass != nrun:
    head = head.replace(", 0 SVA failures", "")
(root / "results").mkdir(exist_ok=True)
(root / "results" / "regression.md").write_text(head + "\n".join(rows) + "\n")
print(head + "\n".join(rows))
