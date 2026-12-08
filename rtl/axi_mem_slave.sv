// -----------------------------------------------------------------------------
// axi_mem_slave: 64 KiB AXI4 memory with out-of-order responses
//
//   * up to PD write and PD read transactions outstanding
//   * W data is taken in AW order (AXI4 has no WID); writes honour WSTRB and
//     FIXED / INCR / WRAP bursts at any size up to the 32-bit bus
//   * B and R are returned OUT OF ORDER across IDs and IN ORDER within an ID.
//     Each response is picked at random (LFSR) from the transactions that are
//     the oldest of their ID. A read burst is never interleaved.
//   * stall (0..127 of 128) throttles every ready and response valid at random
//   * aw_cap limits how many writes may be accepted but not yet have their
//     data (write acceptance capability), like a simple peripheral
// -----------------------------------------------------------------------------
module axi_mem_slave #(
  parameter int          IDW  = 5,
  parameter int          PD   = 8,
  parameter logic [31:0] SEED = 32'h1234_5678
) (
  input  logic           clk, rst_n,
  input  logic [6:0]     stall,
  input  logic [3:0]     aw_cap,
  input  logic           awvalid, output logic awready,
  input  logic [IDW-1:0] awid,
  input  logic [31:0]    awaddr,
  input  logic [7:0]     awlen,
  input  logic [2:0]     awsize,
  input  logic [1:0]     awburst,
  input  logic           wvalid,  output logic wready,
  input  logic [31:0]    wdata,
  input  logic [3:0]     wstrb,
  input  logic           wlast,
  output logic           bvalid,  input  logic bready,
  output logic [IDW-1:0] bid,
  output logic [1:0]     bresp,
  input  logic           arvalid, output logic arready,
  input  logic [IDW-1:0] arid,
  input  logic [31:0]    araddr,
  input  logic [7:0]     arlen,
  input  logic [2:0]     arsize,
  input  logic [1:0]     arburst,
  output logic           rvalid,  input  logic rready,
  output logic [IDW-1:0] rid,
  output logic [31:0]    rdata,
  output logic [1:0]     rresp,
  output logic           rlast
);
  import axi_pkg::*;
  localparam int PW = $clog2(PD);

  typedef struct packed {
    logic [IDW-1:0] id;
    logic [31:0]    addr;
    logic [7:0]     len;
    logic [2:0]     size;
    logic [1:0]     burst;
  } ax_t;

  logic [31:0] mem [16384];
  initial for (int i = 0; i < 16384; i++) mem[i] = 32'h0;

  // ------------------------------------------------------------ randomness
  logic [31:0] lfsr;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) lfsr <= SEED;
    else        lfsr <= {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
  wire st_aw = lfsr[6:0]   < stall;
  wire st_w  = lfsr[13:7]  < stall;
  wire st_b  = lfsr[20:14] < stall;
  wire st_ar = lfsr[27:21] < stall;
  wire st_r  = {lfsr[31:28], lfsr[2:0]} < stall;

  // ------------------------------------------------------------ write path
  ax_t           awq [PD];
  logic [PW-1:0] awq_rp, awq_wp;
  logic [PW:0]   awq_n;
  logic [7:0]    wbeat;
  logic [IDW-1:0] bp_id [PD];        // completed writes waiting for B, oldest first
  logic [PW:0]    bp_n;

  assign awready = awq_n != (PW+1)'(PD) && 4'(awq_n) < aw_cap && !st_aw;
  assign wready  = awq_n != 0 && bp_n != (PW+1)'(PD) && !st_w;

  wire  aw_hs = awvalid && awready;
  wire  w_hs  = wvalid && wready;
  ax_t  wh;
  assign wh = awq[awq_rp];
  wire [31:0] waddr = beat_addr(wh.addr, wh.size, wh.len, wh.burst, wbeat);

  always_ff @(posedge clk) begin
    if (w_hs)
      for (int b = 0; b < 4; b++)
        if (wstrb[b]) mem[waddr[15:2]][8*b +: 8] <= wdata[8*b +: 8];
  end

  // oldest-per-ID candidate selection with a random starting point
  function automatic logic [PW:0] pick_ooo(input logic [IDW-1:0] ids [PD], input logic [PW:0] n,
                                           input logic [PW-1:0] start);
    logic [PD-1:0] cand;
    logic [PW:0]   pick = (PW+1)'(PD);       // PD = none
    for (int i = 0; i < PD; i++) begin
      cand[i] = i < int'(n);
      for (int j = 0; j < i; j++) if (ids[j] == ids[i]) cand[i] = 1'b0;
    end
    for (int k = PD - 1; k >= 0; k--) begin
      automatic int i = (int'(start) + k) % PD;
      if (cand[i]) pick = (PW+1)'(i);
    end
    return pick;
  endfunction

  logic [PW:0] b_sel;
  assign b_sel = pick_ooo(bp_id, bp_n, lfsr[PW+3:4]);
  // a lone completed write waits a few cycles (1 in 4 chance of release per
  // cycle), so later writes on other IDs can overtake it
  wire b_hold  = bp_n < 2 && lfsr[29:28] != 2'b00;
  wire b_load  = (!bvalid || bready) && b_sel != (PW+1)'(PD) && !st_b && !b_hold;
  wire wl_hs   = w_hs && wlast;
  assign bresp = RESP_OKAY;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      awq_rp <= '0; awq_wp <= '0; awq_n <= '0; wbeat <= '0; bp_n <= '0;
      bvalid <= 1'b0; bid <= '0;
    end else begin
      logic [IDW-1:0] ids [PD];
      logic [PW:0]    n;
      if (aw_hs) begin
        awq[awq_wp] <= '{id: awid, addr: awaddr, len: awlen, size: awsize, burst: awburst};
        awq_wp      <= awq_wp + 1'b1;
      end
      if (w_hs) wbeat <= wlast ? 8'd0 : wbeat + 8'd1;
      if (wl_hs) awq_rp <= awq_rp + 1'b1;
      awq_n <= awq_n + (PW+1)'(aw_hs) - (PW+1)'(wl_hs);

      // B pool: remove the selected entry, append the completed write
      ids = bp_id; n = bp_n;
      if (bvalid && bready) bvalid <= 1'b0;
      if (b_load) begin
        bvalid <= 1'b1;
        bid    <= ids[b_sel[PW-1:0]];
        for (int i = 0; i < PD - 1; i++) if (i >= int'(b_sel)) ids[i] = ids[i+1];
        n = n - 1'b1;
      end
      if (wl_hs) begin ids[n[PW-1:0]] = wh.id; n = n + 1'b1; end
      bp_id <= ids; bp_n <= n;
    end
  end

  // ------------------------------------------------------------ read path
  ax_t         rp [PD];              // accepted reads, oldest first
  logic [PW:0] rp_n;
  ax_t         cur;                  // burst being returned
  logic        busy;
  logic [7:0]  rbeat;
  logic [IDW-1:0] rp_ids [PD];
  always_comb for (int i = 0; i < PD; i++) rp_ids[i] = rp[i].id;

  logic [PW:0] r_sel;
  assign r_sel   = pick_ooo(rp_ids, rp_n, lfsr[PW+10:11]);
  assign arready = rp_n != (PW+1)'(PD) && !st_ar;
  assign rresp   = RESP_OKAY;
  wire ar_hs     = arvalid && arready;
  wire r_hs      = rvalid && rready;
  wire r_load    = !busy && r_sel != (PW+1)'(PD);
  wire [31:0] raddr = beat_addr(cur.addr, cur.size, cur.len, cur.burst, rbeat);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rp_n <= '0; busy <= 1'b0; rbeat <= '0;
      rvalid <= 1'b0; rlast <= 1'b0; rid <= '0; rdata <= '0;
    end else begin
      ax_t         q [PD];
      logic [PW:0] n;
      q = rp; n = rp_n;
      if (r_load) begin
        cur   <= q[r_sel[PW-1:0]];
        busy  <= 1'b1;
        rbeat <= '0;
        for (int i = 0; i < PD - 1; i++) if (i >= int'(r_sel)) q[i] = q[i+1];
        n = n - 1'b1;
      end
      if (ar_hs) begin
        q[n[PW-1:0]] = '{id: arid, addr: araddr, len: arlen, size: arsize, burst: arburst};
        n = n + 1'b1;
      end
      rp <= q; rp_n <= n;

      // beat output register: data is captured when the beat is presented
      if (r_hs) begin
        rvalid <= 1'b0;
        if (rlast) busy <= 1'b0;
      end
      if (busy && (!rvalid || rready) && !(r_hs && rlast) && !st_r) begin
        rvalid <= 1'b1;
        rid    <= cur.id;
        rdata  <= mem[raddr[15:2]];
        rlast  <= rbeat == cur.len;
        rbeat  <= rbeat + 8'd1;
      end
    end
  end
endmodule
