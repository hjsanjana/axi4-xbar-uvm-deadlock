`axi_deadlock_test`: both masters issue write bursts to random slaves; the slaves
accept one write at a time. Same stimulus and seeds on both builds.

| seed | W_DEADLOCK_SAFE=1 | W_DEADLOCK_SAFE=0 |
|---:|---|---|
| 1 | passed, 800 writes (2041 beats) | `ap_no_deadlock` fired at cycle 2158 on the master 1 port (stalled since cycle 158); CYCLE: master 0 -> mem1 -> master 1 -> mem0 -> master 0 |
| 2 | passed, 800 writes (2047 beats) | `ap_no_deadlock` fired at cycle 2117 on the mem0 port (stalled since cycle 117); CYCLE: master 0 -> mem0 -> master 1 -> mem1 -> master 0 |
| 3 | passed, 800 writes (2000 beats) | `ap_no_deadlock` fired at cycle 2028 on the master 0 port (stalled since cycle 28); CYCLE: master 0 -> mem1 -> master 1 -> mem0 -> master 0 |
| 4 | passed, 800 writes (2003 beats) | `ap_no_deadlock` fired at cycle 2304 on the master 0 port (stalled since cycle 304); CYCLE: master 0 -> mem0 -> master 1 -> mem1 -> master 0 |
| 5 | passed, 800 writes (1936 beats) | `ap_no_deadlock` fired at cycle 2384 on the master 0 port (stalled since cycle 384); CYCLE: master 0 -> mem0 -> master 1 -> mem1 -> master 0 |

Wait-for graph printed by the testbench for seed 1 on the unsafe build:

```
[WAIT-FOR] no handshake for 1900 cycles; W-channel wait-for graph:
[WAIT-FOR]   master 0 owes W data to mem1 (3 bursts pending)
[WAIT-FOR]   master 1 owes W data to mem0 (5 bursts pending)
[WAIT-FOR]   mem0 takes W only from master 0 next
[WAIT-FOR]   mem1 takes W only from master 1 next
[WAIT-FOR]   CYCLE: master 0 -> mem1 -> master 1 -> mem0 -> master 0
[21635000] %Error: axi_chk.sv:157: Assertion failed in tb_top.g_conn[1].u_chk_m.ap_no_deadlock: DEADLOCK: 5 transactions outstanding (5 writes still owe W data) and no handshake on any channel for 2000 cycles
```
