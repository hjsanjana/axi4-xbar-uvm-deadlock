#!/usr/bin/env bash
# Regression: every test x N seeds, JOBS at a time, then a results summary.
#   regress.sh <sim> <outdir> <seeds>
set -uo pipefail
SIM="$1"; OUT="$2"; SEEDS="${3:-3}"
JOBS="${JOBS:-2}"
TESTS="axi_random_test axi_same_id_test axi_ooo_test axi_burst_test axi_decerr_test axi_backpressure_test axi_hotspot_test axi_deadlock_test axi_full_test"
mkdir -p "$OUT"
rm -f "$OUT"/*.log

jobs_list() {
  for t in $TESTS; do
    for s in $(seq 1 "$SEEDS"); do
      echo "$t $(( (s * 7919 + ${#t} * 104729) % 100000 + 1 ))"
    done
  done
}

run_one() {
  local t=$1 s=$2
  "$SIM" +UVM_TESTNAME="$t" +verilator+seed+"$s" > "$OUT/${t}_${s}.log" 2>&1
  if grep -q "TEST PASSED" "$OUT/${t}_${s}.log"; then echo "PASS $t $s"; else echo "FAIL $t $s"; fi
}
export -f run_one; export SIM OUT

start=$(date +%s)
jobs_list | xargs -P "$JOBS" -n 2 bash -c 'run_one "$0" "$1"' | tee "$OUT/results.txt"
end=$(date +%s)
pass=$(grep -c '^PASS' "$OUT/results.txt"); fail=$(grep -c '^FAIL' "$OUT/results.txt")
echo "regression: $pass passed, $fail failed in $((end - start)) s"
python3 "$(dirname "$0")/summarize.py" "$OUT"
[ "$fail" -eq 0 ]
