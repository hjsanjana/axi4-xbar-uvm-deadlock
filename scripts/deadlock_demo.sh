#!/usr/bin/env bash
# Deadlock demo: run axi_deadlock_test on the shipped crossbar
# (W_DEADLOCK_SAFE=1) and on the unsafe build (W_DEADLOCK_SAFE=0).
#   The safe build must pass every seed.
#   The unsafe build must be stopped by the bounded-liveness SVA (ap_no_deadlock).
#   deadlock_demo.sh <safe sim> <unsafe sim> <outdir> [seeds]
set -uo pipefail
SAFE="$1"; UNSAFE="$2"; OUT="$3"; SEEDS="${4:-5}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$OUT" "$ROOT/results"
md="$ROOT/results/deadlock.md"
ok=1
{
  echo "\`axi_deadlock_test\`: both masters issue write bursts to random slaves; the slaves"
  echo "accept one write at a time. Same stimulus and seeds on both builds."
  echo
  echo "| seed | W_DEADLOCK_SAFE=1 | W_DEADLOCK_SAFE=0 |"
  echo "|---:|---|---|"
} > "$md"
for s in $(seq 1 "$SEEDS"); do
  "$SAFE"   +UVM_TESTNAME=axi_deadlock_test +verilator+seed+"$s" > "$OUT/safe_$s.log" 2>&1
  "$UNSAFE" +UVM_TESTNAME=axi_deadlock_test +verilator+seed+"$s" > "$OUT/unsafe_$s.log" 2>&1
  if grep -q "TEST PASSED" "$OUT/safe_$s.log"; then
    sres="passed, $(grep -oE '[0-9]+ writes \([0-9]+ beats\)' "$OUT/safe_$s.log" | head -1)"
  else
    sres="**FAILED**"; ok=0
  fi
  if grep -q "Assertion failed in .*ap_no_deadlock" "$OUT/unsafe_$s.log"; then
    t=$(grep -m1 -oE '^\[[0-9]+\] %Error: axi_chk.sv:[0-9]+: Assertion failed in [^:]+ap_no_deadlock' "$OUT/unsafe_$s.log" \
        | sed -E 's/^\[([0-9]+)\].*in tb_top\.g_conn\[([0-9])\]\.u_chk_(.)\..*/\1 \2 \3/')
    read -r ps port side <<< "$t"
    cyc=$(( ps / 10000 - 5 ))
    where=$([ "$side" = m ] && echo "master $port port" || echo "mem$port port")
    cycle=$(grep -m1 -oE 'CYCLE: .*' "$OUT/unsafe_$s.log" || echo "")
    ures="\`ap_no_deadlock\` fired at cycle $cyc on the $where (stalled since cycle $((cyc - 2000)))${cycle:+; $cycle}"
  else
    ures="**not detected**"; ok=0
  fi
  echo "| $s | $sres | $ures |" >> "$md"
  echo "seed $s | safe: $sres | unsafe: $ures"
done
echo >> "$md"
echo "Wait-for graph printed by the testbench for seed 1 on the unsafe build:" >> "$md"
echo >> "$md"
echo '```' >> "$md"
grep -E '^\[WAIT-FOR\]|ap_no_deadlock' "$OUT/unsafe_1.log" | head -12 >> "$md"
echo '```' >> "$md"
[ "$ok" -eq 1 ] && echo "deadlock demo: OK" || { echo "deadlock demo: FAILED"; exit 1; }
