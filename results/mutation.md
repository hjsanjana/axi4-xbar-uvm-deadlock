18/18 mutants killed. Tests are tried in the order axi_full_test, axi_deadlock_test, axi_same_id_test, axi_burst_test, axi_decerr_test, axi_ooo_test, axi_backpressure_test, axi_hotspot_test; the first failure is listed.

| # | injected bug | file | caught by |
|---|---|---|---|
| 0 | deadlock-avoidance rule removed (AW to a 2nd slave while W still owed) | `axi_xbar.sv` | `ap_no_deadlock` SVA (master 1 port) in `axi_deadlock_test` |
| 1 | same-ID write hazard ignored (one ID outstanding at two slaves) | `axi_xbar.sv` | scoreboard `ORDER` in `axi_full_test` |
| 2 | same-ID read hazard ignored | `axi_xbar.sv` | `ap_rlast_missing` SVA (master 1 port) in `axi_full_test` |
| 3 | master index dropped from the slave-side AWID | `axi_xbar.sv` | `ap_b_after_wlast` SVA (master 0 port) in `axi_full_test` |
| 4 | master's W-destination FIFO popped on every beat, not on WLAST | `axi_xbar.sv` | `ap_no_deadlock` SVA (master 0 port) in `axi_full_test` |
| 5 | slave W-order FIFO records the previous arbitration winner | `axi_xbar.sv` | `ap_wlast_count` SVA (mem1 port) in `axi_full_test` |
| 6 | B routed on the wrong ID bit | `axi_xbar.sv` | `ap_b_after_wlast` SVA (master 1 port) in `axi_full_test` |
| 7 | B grant not held while BREADY is low | `axi_xbar.sv` | `ap_b_stable` SVA (master 1 port) in `axi_deadlock_test` |
| 8 | R grant not held for the rest of a burst | `axi_xbar.sv` | `ap_rlast_missing` SVA (master 1 port) in `axi_full_test` |
| 9 | outstanding-write counter never decremented | `axi_xbar.sv` | `ap_aw_wait` SVA (master 1 port) in `axi_full_test` |
| 10 | address decode aliases unmapped space onto the slaves | `axi_xbar.sv` | scoreboard `ROUTE` in `axi_full_test` |
| 11 | DECERR slave answers writes with OKAY | `axi_err_slave.sv` | scoreboard `DECERR` in `axi_full_test` |
| 12 | DECERR slave ends every read burst after one beat | `axi_err_slave.sv` | `ap_rlast_count` SVA (master 0 port) in `axi_full_test` |
| 13 | memory ignores WSTRB | `axi_mem_slave.sv` | scoreboard `DATA` in `axi_full_test` |
| 14 | memory reorders responses within one ID | `axi_mem_slave.sv` | `ap_rlast_missing` SVA (master 1 port) in `axi_full_test` |
| 15 | WRAP bursts do not wrap | `axi_pkg.sv` | scoreboard `DATA` in `axi_full_test` |
| 16 | FIXED bursts increment | `axi_pkg.sv` | scoreboard `DATA` in `axi_full_test` |
| 17 | narrow INCR bursts step 4 bytes per beat | `axi_pkg.sv` | scoreboard `DATA` in `axi_full_test` |
