// -----------------------------------------------------------------------------
// axi_chk: AXI4 protocol and bounded-liveness checker for one port.
// One instance watches each master port and each slave port.
//
// Safety (concurrent SVA)
//   ap_*_stable       VALID held and payload stable until READY
//   ap_*_legal        burst/size/len legal, WRAP aligned, INCR inside 4 KiB
//   ap_no_exokay      no EXOKAY (no exclusive accesses are issued)
// Transaction tracking
//   ap_wlast_count    WLAST on exactly beat len+1 of its burst; W bursts pair
//                     with AWs in order, and W may run ahead of its AW
//   ap_b_after_wlast  a B only for an ID whose write data is complete
//   ap_r_has_ar       every R beat belongs to an outstanding AR of that ID
//   ap_rlast_count    RLAST on exactly beat len+1, per ID
// Bounded liveness (deadlock detection)
//   ap_*_wait         VALID never waits more than MAX_WAIT cycles for READY
//   ap_txn_age        every AW/AR completes (B / RLAST) within MAX_AGE cycles
//   ap_no_deadlock    with transactions outstanding, some handshake happens on
//                     some channel at least every MAX_IDLE cycles
// -----------------------------------------------------------------------------
module axi_chk #(
  parameter int MAX_WAIT = 4000,
  parameter int MAX_IDLE = 2000,
  parameter int MAX_AGE  = 20000
) (axi_if bus);
  wire clk   = bus.clk;
  wire rst_n = bus.rst_n;

  wire aw_hs = bus.awvalid && bus.awready;
  wire w_hs  = bus.wvalid  && bus.wready;
  wire b_hs  = bus.bvalid  && bus.bready;
  wire ar_hs = bus.arvalid && bus.arready;
  wire r_hs  = bus.rvalid  && bus.rready;

  // ------------------------------------------------------------ handshakes
  property p_hold(v, r, d);
    @(posedge clk) disable iff (!rst_n) v && !r |=> v && $stable(d);
  endproperty
  ap_aw_stable: assert property (p_hold(bus.awvalid, bus.awready,
                                        {bus.awid, bus.awaddr, bus.awlen, bus.awsize, bus.awburst}));
  ap_w_stable:  assert property (p_hold(bus.wvalid, bus.wready, {bus.wdata, bus.wstrb, bus.wlast}));
  ap_b_stable:  assert property (p_hold(bus.bvalid, bus.bready, {bus.bid, bus.bresp}));
  ap_ar_stable: assert property (p_hold(bus.arvalid, bus.arready,
                                        {bus.arid, bus.araddr, bus.arlen, bus.arsize, bus.arburst}));
  ap_r_stable:  assert property (p_hold(bus.rvalid, bus.rready,
                                        {bus.rid, bus.rdata, bus.rresp, bus.rlast}));

  // ------------------------------------------------------------ legal requests
  function automatic bit legal(logic [31:0] a, logic [7:0] len, logic [2:0] size, logic [1:0] burst);
    int unsigned bytes = 1 << size;
    if (size > 3'd2 || burst == 2'b11) return 0;
    case (burst)
      2'b10:   return (len == 1 || len == 3 || len == 7 || len == 15) && (a & (bytes - 1)) == 0;
      2'b00:   return len <= 15;
      default: return ((a & ~(bytes - 1)) & 32'hFFF) + (len + 1) * bytes <= 4096;
    endcase
  endfunction
  ap_aw_legal: assert property (@(posedge clk) disable iff (!rst_n)
                                bus.awvalid |-> legal(bus.awaddr, bus.awlen, bus.awsize, bus.awburst));
  ap_ar_legal: assert property (@(posedge clk) disable iff (!rst_n)
                                bus.arvalid |-> legal(bus.araddr, bus.arlen, bus.arsize, bus.arburst));
  ap_no_exokay: assert property (@(posedge clk) disable iff (!rst_n)
                                 (bus.bvalid |-> bus.bresp != 2'b01) and (bus.rvalid |-> bus.rresp != 2'b01));

  // ------------------------------------------------------------ transaction tracking
  typedef struct { int id; longint t; bit rd; } ot_t;
  int unsigned aw_len_q[$];       // writes whose data is not complete, AW order
  int unsigned early_w[$];        // W bursts completed before their AW arrived
  int unsigned aw_id_q[$];
  int unsigned wbeats;
  int unsigned wdone   [256];     // writes with data complete, waiting for B
  int unsigned ar_len_q[256][$];  // reads waiting for data, per ID
  int unsigned rbeats  [256];
  ot_t         ot[$];             // everything outstanding, oldest first
  longint      cyc;
  int unsigned idle, aw_wait, w_wait, b_wait, ar_wait, r_wait;

  function automatic void retire(int id, bit rd);
    foreach (ot[i]) if (ot[i].id == id && ot[i].rd == rd) begin ot.delete(i); return; end
  endfunction

  always @(posedge clk) begin
    if (!rst_n) begin
      aw_len_q.delete(); aw_id_q.delete(); early_w.delete(); ot.delete();
      wbeats = 0; cyc = 0; idle = 0;
      aw_wait = 0; w_wait = 0; b_wait = 0; ar_wait = 0; r_wait = 0;
      for (int i = 0; i < 256; i++) begin wdone[i] = 0; rbeats[i] = 0; ar_len_q[i].delete(); end
    end else begin
      cyc++;
      if (aw_hs) begin
        ot.push_back('{id: bus.awid, t: cyc, rd: 0});
        if (early_w.size() != 0) begin
          ap_wlast_count_early: assert (early_w[0] == bus.awlen + 1)
            else $error("W burst of %0d beats sent ahead of an AW with len %0d", early_w[0], bus.awlen);
          void'(early_w.pop_front());
          wdone[bus.awid]++;
        end else begin
          aw_len_q.push_back(bus.awlen); aw_id_q.push_back(bus.awid);
        end
      end
      // W may run ahead of its AW (AXI4 allows either order). Bursts pair
      // with AWs strictly in order; a burst that finishes before its AW
      // arrives waits in early_w until the AW does.
      if (w_hs) begin
        automatic int head = early_w.size();   // AW index this burst pairs with
        wbeats++;
        if (head < aw_len_q.size()) begin
          if (bus.wlast) begin
            ap_wlast_count: assert (wbeats == aw_len_q[head] + 1)
              else $error("WLAST on beat %0d of a %0d-beat burst (id %0h)", wbeats, aw_len_q[head] + 1, aw_id_q[head]);
          end else begin
            ap_wlast_missing: assert (wbeats < aw_len_q[head] + 1)
              else $error("no WLAST on beat %0d of a %0d-beat burst", wbeats, aw_len_q[head] + 1);
          end
        end
        if (bus.wlast) begin
          if (head < aw_len_q.size()) begin
            wdone[aw_id_q[head]]++;
            void'(aw_len_q.pop_front()); void'(aw_id_q.pop_front());
          end else early_w.push_back(wbeats);
          wbeats = 0;
        end
      end
      if (b_hs) begin
        ap_b_after_wlast: assert (wdone[bus.bid] != 0)
          else $error("B for id %0h with no completed write data", bus.bid);
        if (wdone[bus.bid] != 0) wdone[bus.bid]--;
        retire(bus.bid, 0);
      end
      if (ar_hs) begin
        ar_len_q[bus.arid].push_back(bus.arlen);
        ot.push_back('{id: bus.arid, t: cyc, rd: 1});
      end
      if (r_hs) begin
        ap_r_has_ar: assert (ar_len_q[bus.rid].size() != 0)
          else $error("R beat for id %0h with no outstanding AR", bus.rid);
        if (ar_len_q[bus.rid].size() != 0) begin
          rbeats[bus.rid]++;
          if (bus.rlast) begin
            ap_rlast_count: assert (rbeats[bus.rid] == ar_len_q[bus.rid][0] + 1)
              else $error("RLAST on beat %0d of a %0d-beat burst (id %0h)",
                          rbeats[bus.rid], ar_len_q[bus.rid][0] + 1, bus.rid);
            void'(ar_len_q[bus.rid].pop_front());
            rbeats[bus.rid] = 0;
            retire(bus.rid, 1);
          end else begin
            ap_rlast_missing: assert (rbeats[bus.rid] < ar_len_q[bus.rid][0] + 1)
              else $error("no RLAST on beat %0d of a %0d-beat burst", rbeats[bus.rid], ar_len_q[bus.rid][0] + 1);
          end
        end
      end

      // ---------------------------------------------------------- liveness
      aw_wait = (bus.awvalid && !bus.awready) ? aw_wait + 1 : 0;
      w_wait  = (bus.wvalid  && !bus.wready)  ? w_wait  + 1 : 0;
      b_wait  = (bus.bvalid  && !bus.bready)  ? b_wait  + 1 : 0;
      ar_wait = (bus.arvalid && !bus.arready) ? ar_wait + 1 : 0;
      r_wait  = (bus.rvalid  && !bus.rready)  ? r_wait  + 1 : 0;
      ap_aw_wait: assert (aw_wait < MAX_WAIT) else $error("AWVALID waited %0d cycles for AWREADY", aw_wait);
      ap_w_wait:  assert (w_wait  < MAX_WAIT) else $error("WVALID waited %0d cycles for WREADY", w_wait);
      ap_b_wait:  assert (b_wait  < MAX_WAIT) else $error("BVALID waited %0d cycles for BREADY", b_wait);
      ap_ar_wait: assert (ar_wait < MAX_WAIT) else $error("ARVALID waited %0d cycles for ARREADY", ar_wait);
      ap_r_wait:  assert (r_wait  < MAX_WAIT) else $error("RVALID waited %0d cycles for RREADY", r_wait);

      if (ot.size() != 0) begin
        ap_txn_age: assert (cyc - ot[0].t < MAX_AGE)
          else $error("%s id %0h outstanding for %0d cycles", ot[0].rd ? "read" : "write", ot[0].id, cyc - ot[0].t);
      end
      idle = (ot.size() != 0 && !(aw_hs || w_hs || b_hs || ar_hs || r_hs)) ? idle + 1 : 0;
      ap_no_deadlock: assert (idle < MAX_IDLE)
        else $error("DEADLOCK: %0d transactions outstanding (%0d writes still owe W data) and no handshake on any channel for %0d cycles",
                    ot.size(), aw_len_q.size(), idle);
    end
  end
endmodule
