#!/usr/bin/env python3
"""Mutation testing: inject known interconnect bugs into a copy of the RTL,
rebuild the UVM testbench and check that the environment catches every one.

    python3 scripts/mutation_test.py [--only N] [--jobs J]

A mutant is killed when any test fails: scoreboard mismatch, protocol SVA,
bounded-liveness SVA or driver error. Results -> results/mutation.md

Two earlier candidates turned out to be equivalent mutants and were replaced:
  * dropping the W destination check (wd_head[m] == t): with W_DEADLOCK_SAFE=1
    every pending W burst of a master targets one slave, so wo_head[t] == m
    already implies it
  * not realigning unaligned INCR beats: the memory indexes 32-bit words with
    addr[15:2], and an unaligned offset below the transfer size never
    crosses a word, so the behaviour is identical
"""
import argparse
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(os.environ.get("SRC", Path(__file__).resolve().parent.parent))
XB, MEM, ERR, PKG = "rtl/axi_xbar.sv", "rtl/axi_mem_slave.sv", "rtl/axi_err_slave.sv", "rtl/axi_pkg.sv"

MUTANTS = [
    ("deadlock-avoidance rule removed (AW to a 2nd slave while W still owed)", XB,
     "aw_wblk[m] = W_DEADLOCK_SAFE && wd_n[m] != 0", "aw_wblk[m] = 1'b0 && wd_n[m] != 0"),
    ("same-ID write hazard ignored (one ID outstanding at two slaves)", XB,
     "aw_haz[m]  = wcnt[m][m_awid[m]] != 0 &&", "aw_haz[m]  = 1'b0 && wcnt[m][m_awid[m]] != 0 &&"),
    ("same-ID read hazard ignored", XB,
     "ar_haz[m]  = rcnt[m][m_arid[m]] != 0 &&", "ar_haz[m]  = 1'b0 && rcnt[m][m_arid[m]] != 0 &&"),
    ("master index dropped from the slave-side AWID", XB,
     "t_awid[t]    = {aw_pick[t], awq[t][aw_pick[t]][0].id};", "t_awid[t]    = {MW'(0), awq[t][aw_pick[t]][0].id};"),
    ("master's W-destination FIFO popped on every beat, not on WLAST", XB,
     "automatic logic pop = w_hs[m] && m_wlast[m];", "automatic logic pop = w_hs[m];"),
    ("slave W-order FIFO records the previous arbitration winner", XB,
     "wo_q[t][wo_wp[t]] <= aw_pick[t];", "wo_q[t][wo_wp[t]] <= aw_last[t];"),
    ("B routed on the wrong ID bit", XB,
     "req[t] = t_bvalid[t] && t_bid[t][IDW +: MW] == MW'(m);", "req[t] = t_bvalid[t] && t_bid[t][0] == MW'(m);"),
    ("B grant not held while BREADY is low", XB,
     "b_pick[m]   = b_lock[m] ? b_sel[m] : rr_t(req, b_last[m]);", "b_pick[m]   = rr_t(req, b_last[m]);"),
    ("R grant not held for the rest of a burst", XB,
     "r_pick[m]   = r_lock[m] ? r_sel[m] : rr_t(req, r_last[m]);", "r_pick[m]   = rr_t(req, r_last[m]);"),
    ("outstanding-write counter never decremented", XB,
     "wcnt[m][i] <= wcnt[m][i] + 4'(wi) - 4'(wd);", "wcnt[m][i] <= wcnt[m][i] + 4'(wi);"),
    ("address decode aliases unmapped space onto the slaves", XB,
     "return (a[31:16] < 16'(NS)) ? TW'(a[31:16]) : TW'(NS);", "return TW'(a[16]);"),
    ("DECERR slave answers writes with OKAY", ERR,
     "assign bresp   = axi_pkg::RESP_DECERR;", "assign bresp   = axi_pkg::RESP_OKAY;"),
    ("DECERR slave ends every read burst after one beat", ERR,
     "assign rlast   = rbeat == rq_len[rq_rp];", "assign rlast   = 1'b1;"),
    ("memory ignores WSTRB", MEM,
     "if (wstrb[b]) mem[waddr[15:2]][8*b +: 8] <= wdata[8*b +: 8];", "mem[waddr[15:2]][8*b +: 8] <= wdata[8*b +: 8];"),
    ("memory reorders responses within one ID", MEM,
     "for (int j = 0; j < i; j++) if (ids[j] == ids[i]) cand[i] = 1'b0;", ""),
    ("WRAP bursts do not wrap", PKG,
     "return lower + ((start - lower + 32'(n) * bytes) & (total - 1));", "return start + 32'(n) * bytes;"),
    ("FIXED bursts increment", PKG,
     "      BURST_FIXED: return start;\n", ""),
    ("narrow INCR bursts step 4 bytes per beat", PKG,
     "default: return (n == 0) ? start : aligned + 32'(n) * bytes;", "default: return (n == 0) ? start : aligned + 32'(n) * 4;"),
]
TESTS = ["axi_full_test", "axi_deadlock_test", "axi_same_id_test", "axi_burst_test", "axi_decerr_test",
         "axi_ooo_test", "axi_backpressure_test", "axi_hotspot_test"]


def first_failure(log):
    m = re.search(r"Assertion failed in tb_top\.g_conn\[(\d)\]\.u_chk_(m|s)\.(?:\w+\.)*(\w+)", log)
    if m:
        port = f"master {m.group(1)}" if m.group(2) == "m" else f"mem{m.group(1)}"
        return f"`{m.group(3)}` SVA ({port} port)"
    m = re.search(r"UVM_(?:ERROR|FATAL) @ \d+: \S+ \[(\w+)\]", log)
    if m:
        return f"scoreboard `{m.group(1)}`"
    return "test failed"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--only", type=int, action="append")
    ap.add_argument("--jobs", default="2")
    args = ap.parse_args()
    uvm = os.environ.get("UVM_HOME", str(ROOT / "third_party" / "uvm"))
    picks = args.only or range(len(MUTANTS))
    rows, killed = [], 0
    for i in picks:
        name, path, old, new = MUTANTS[i]
        work = Path(tempfile.mkdtemp(prefix="axi_mut"))
        for d in ("rtl", "dv", "scripts"):
            shutil.copytree(ROOT / d, work / d)
        shutil.copy(ROOT / "Makefile", work)
        src = (work / path).read_text()
        assert src.count(old) == 1, f"mutant {i} '{name}' does not apply"
        (work / path).write_text(src.replace(old, new, 1))
        b = subprocess.run(["make", "-s", "sim", f"SRC={work}", f"BUILD={work}/build", f"UVM_HOME={uvm}",
                            f"JOBS={args.jobs}"], cwd=work, capture_output=True, text=True)
        if b.returncode != 0:
            print(b.stdout[-2000:], b.stderr[-2000:])
            sys.exit(f"mutant {i} failed to build")
        caught = None
        for t in TESTS:
            p = subprocess.run([str(work / "build/obj/Vtb_top"), f"+UVM_TESTNAME={t}", "+verilator+seed+1"],
                               capture_output=True, text=True, timeout=900)
            log = p.stdout + p.stderr
            if "TEST PASSED" not in log:
                caught = f"{first_failure(log)} in `{t}`"
                break
        shutil.rmtree(work, ignore_errors=True)
        killed += caught is not None
        rows.append(f"| {i} | {name} | `{Path(path).name}` | {caught or '**SURVIVED**'} |")
        print(f"[{i}] {'KILLED  ' if caught else 'SURVIVED'} {name}: {caught}", flush=True)
    res = ROOT / "results" / "mutation.md"
    res.parent.mkdir(exist_ok=True)
    res.write_text(f"{killed}/{len(rows)} mutants killed. Tests are tried in the order "
                   f"{', '.join(TESTS)}; the first failure is listed.\n\n"
                   "| # | injected bug | file | caught by |\n|---|---|---|---|\n" + "\n".join(rows) + "\n")
    print(f"{killed}/{len(rows)} mutants killed")
    sys.exit(0 if killed == len(rows) else 1)


if __name__ == "__main__":
    main()
