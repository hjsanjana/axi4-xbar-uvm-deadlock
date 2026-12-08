27/27 runs passed. 23700 AXI transactions (402299 data beats) checked end to end: 22005 requests routed and 22005 responses paired between master and slave ports, 601108 read bytes compared against the reference memory, 1695 DECERR transactions, 4949 out-of-order completions; 0 mismatches, 0 SVA failures.

| test | runs passed | writes / reads | beats | bytes checked | DECERR wr / rd | out-of-order wr / rd | ID-hazard stall cycles aw / ar | W-order stall cycles | best coverage: txn / order / xbar |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| `axi_backpressure_test` | 3/3 | 581 / 619 | 31787 | 54794 | 24 / 18 | 7 / 344 | 1984 / 40400 | 21664 | 100.0 / 100.0 / 100.0 % |
| `axi_burst_test` | 3/3 | 776 / 724 | 26224 | 34305 | 21 / 26 | 31 / 285 | 3192 / 5115 | 12654 | 100.0 / 100.0 / 100.0 % |
| `axi_deadlock_test` | 3/3 | 2400 / 0 | 6002 | 0 | 0 / 0 | 168 / 0 | 0 / 0 | 9204 | 48.9 / 41.7 / 42.9 % |
| `axi_decerr_test` | 3/3 | 891 / 909 | 47329 | 51561 | 368 / 362 | 19 / 338 | 2843 / 13146 | 17100 | 100.0 / 100.0 / 85.7 % |
| `axi_full_test` | 3/3 | 4497 / 4503 | 213169 | 326505 | 295 / 242 | 88 / 1643 | 34049 / 96051 | 84107 | 100.0 / 100.0 / 100.0 % |
| `axi_hotspot_test` | 3/3 | 900 / 900 | 14815 | 23841 | 37 / 40 | 20 / 561 | 533 / 1924 | 3164 | 96.7 / 100.0 / 100.0 % |
| `axi_ooo_test` | 3/3 | 1223 / 1177 | 6088 | 9856 | 58 / 48 | 123 / 650 | 792 / 2632 | 3433 | 76.7 / 100.0 / 100.0 % |
| `axi_random_test` | 3/3 | 867 / 933 | 47145 | 84720 | 46 / 34 | 14 / 505 | 1500 / 18227 | 16852 | 100.0 / 100.0 / 100.0 % |
| `axi_same_id_test` | 3/3 | 891 / 909 | 9740 | 15526 | 35 / 41 | 18 / 135 | 4241 / 4811 | 2094 | 96.7 / 100.0 / 100.0 % |
