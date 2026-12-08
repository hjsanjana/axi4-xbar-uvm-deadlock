#!/usr/bin/env bash
# Build the checker self-test and run every mode: mode 0 must finish cleanly,
# the illegal modes must each trip the expected assertion.
#   sva_selftest.sh <src root> <build dir>
set -uo pipefail
SRC="$1"; OUT="$2"
mkdir -p "$OUT"
verilator --binary --timing --assert -Wno-fatal -Wno-lint -Wno-style --top-module axi_chk_selftest \
  -Mdir "$OUT/obj" "$SRC/dv/tb/axi_if.sv" "$SRC/dv/sva/axi_chk.sv" "$SRC/dv/sva/axi_chk_selftest.sv" \
  -o Vsel > "$OUT/build.log" 2>&1 || { grep -m 20 "%Error" "$OUT/build.log"; exit 1; }
ok=1
expect=("" ap_wlast_count_early ap_b_after_wlast ap_aw_stable ap_no_deadlock)
for m in 0 1 2 3 4; do
  "$OUT/obj/Vsel" +mode=$m > "$OUT/mode$m.log" 2>&1
  if [ "$m" -eq 0 ]; then
    if grep -q "finished without checker failures" "$OUT/mode$m.log" && ! grep -q "Assertion failed" "$OUT/mode$m.log"; then
      echo "mode 0 (legal, W before AW): clean"; else echo "mode 0: UNEXPECTED FAILURE"; ok=0; fi
  else
    if grep -q "Assertion failed in .*${expect[$m]}" "$OUT/mode$m.log"; then
      echo "mode $m: ${expect[$m]} fired as expected"; else echo "mode $m: ${expect[$m]} did NOT fire"; ok=0; fi
  fi
done
[ "$ok" -eq 1 ]
