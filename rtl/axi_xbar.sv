// -----------------------------------------------------------------------------
// axi_xbar: NM x NS AXI4 crossbar (32-bit address and data)
//
//   * address map: slave s owns [s * 64 KiB, (s + 1) * 64 KiB); anything else
//     goes to an internal DECERR slave
//   * AW: one small decoupling queue per (slave, master) pair, so a master can
//     post write addresses to several slaves while one of them is stalled. Each
//     slave drains its queues round-robin.
//   * AR: per-slave round-robin arbiter, grant held until the handshake
//   * W:  data follows AW order. Per master: FIFO of AW destinations.
//         Per slave: FIFO of which master's AW it accepted, in order.
//   * B/R: routed back on the master-index bits of the extended slave ID;
//         per-master round-robin, R grant held for a whole burst
//   * same-ID rule: a master may not have one AXI ID outstanding to two
//     different slaves at once (responses could otherwise come back out of
//     order), so such an AW/AR waits for the earlier ones to complete
//
// W_DEADLOCK_SAFE
//   Decoupled AW queues let two slaves accept AWs from two masters in opposite
//   orders. Every slave insists on W data in its own AW order, and every master
//   sends W in its own AW order, so a cycle can form: the classic AXI write
//   deadlock. With W_DEADLOCK_SAFE=1, a master cannot post an AW to slave B
//   while it still owes W data to a different slave A. That keeps each
//   master's outstanding W bursts on a single slave and breaks the cycle.
//   With 0 the interconnect is faster but can deadlock; the UVM deadlock test
//   and the bounded-liveness SVA show it.
// -----------------------------------------------------------------------------
module axi_xbar #(
  parameter int NM  = 2,
  parameter int NS  = 2,
  parameter int IDW = 4,
  parameter int QD  = 2,             // AW queue depth per (slave, master)
  parameter int OD  = 8,             // outstanding-W FIFO depth (per master / per slave)
  parameter bit W_DEADLOCK_SAFE = 1'b1,
  localparam int MW   = (NM > 1) ? $clog2(NM) : 1,
  localparam int SIDW = IDW + MW,
  localparam int NT   = NS + 1,      // targets: NS slaves + DECERR slave
  localparam int TW   = $clog2(NT)
) (
  input  logic                    clk,
  input  logic                    rst_n,
  // ---------------------------------------------------------------- masters
  input  logic [NM-1:0]           m_awvalid,
  output logic [NM-1:0]           m_awready,
  input  logic [NM-1:0][IDW-1:0]  m_awid,
  input  logic [NM-1:0][31:0]     m_awaddr,
  input  logic [NM-1:0][7:0]      m_awlen,
  input  logic [NM-1:0][2:0]      m_awsize,
  input  logic [NM-1:0][1:0]      m_awburst,
  input  logic [NM-1:0]           m_wvalid,
  output logic [NM-1:0]           m_wready,
  input  logic [NM-1:0][31:0]     m_wdata,
  input  logic [NM-1:0][3:0]      m_wstrb,
  input  logic [NM-1:0]           m_wlast,
  output logic [NM-1:0]           m_bvalid,
  input  logic [NM-1:0]           m_bready,
  output logic [NM-1:0][IDW-1:0]  m_bid,
  output logic [NM-1:0][1:0]      m_bresp,
  input  logic [NM-1:0]           m_arvalid,
  output logic [NM-1:0]           m_arready,
  input  logic [NM-1:0][IDW-1:0]  m_arid,
  input  logic [NM-1:0][31:0]     m_araddr,
  input  logic [NM-1:0][7:0]      m_arlen,
  input  logic [NM-1:0][2:0]      m_arsize,
  input  logic [NM-1:0][1:0]      m_arburst,
  output logic [NM-1:0]           m_rvalid,
  input  logic [NM-1:0]           m_rready,
  output logic [NM-1:0][IDW-1:0]  m_rid,
  output logic [NM-1:0][31:0]     m_rdata,
  output logic [NM-1:0][1:0]      m_rresp,
  output logic [NM-1:0]           m_rlast,
  // ---------------------------------------------------------------- slaves
  output logic [NS-1:0]           s_awvalid,
  input  logic [NS-1:0]           s_awready,
  output logic [NS-1:0][SIDW-1:0] s_awid,
  output logic [NS-1:0][31:0]     s_awaddr,
  output logic [NS-1:0][7:0]      s_awlen,
  output logic [NS-1:0][2:0]      s_awsize,
  output logic [NS-1:0][1:0]      s_awburst,
  output logic [NS-1:0]           s_wvalid,
  input  logic [NS-1:0]           s_wready,
  output logic [NS-1:0][31:0]     s_wdata,
  output logic [NS-1:0][3:0]      s_wstrb,
  output logic [NS-1:0]           s_wlast,
  input  logic [NS-1:0]           s_bvalid,
  output logic [NS-1:0]           s_bready,
  input  logic [NS-1:0][SIDW-1:0] s_bid,
  input  logic [NS-1:0][1:0]      s_bresp,
  output logic [NS-1:0]           s_arvalid,
  input  logic [NS-1:0]           s_arready,
  output logic [NS-1:0][SIDW-1:0] s_arid,
  output logic [NS-1:0][31:0]     s_araddr,
  output logic [NS-1:0][7:0]      s_arlen,
  output logic [NS-1:0][2:0]      s_arsize,
  output logic [NS-1:0][1:0]      s_arburst,
  input  logic [NS-1:0]           s_rvalid,
  output logic [NS-1:0]           s_rready,
  input  logic [NS-1:0][SIDW-1:0] s_rid,
  input  logic [NS-1:0][31:0]     s_rdata,
  input  logic [NS-1:0][1:0]      s_rresp,
  input  logic [NS-1:0]           s_rlast,
  // ---------------------------------------------------------------- debug
  output logic [NM-1:0]           dbg_aw_hazard,   // AW held: same ID outstanding elsewhere
  output logic [NM-1:0]           dbg_ar_hazard,   // AR held: same ID outstanding elsewhere
  output logic [NM-1:0]           dbg_aw_wblock    // AW held by the deadlock-avoidance rule
);
  localparam int NID = 1 << IDW;
  localparam int QW  = $clog2(QD + 1);
  localparam int OW  = $clog2(OD);

  typedef struct packed {
    logic [IDW-1:0] id;
    logic [31:0]    addr;
    logic [7:0]     len;
    logic [2:0]     size;
    logic [1:0]     burst;
  } ax_t;

  function automatic logic [TW-1:0] decode(input logic [31:0] a);
    return (a[31:16] < 16'(NS)) ? TW'(a[31:16]) : TW'(NS);
  endfunction

  // round-robin: first requester after 'last'
  function automatic logic [MW-1:0] rr_m(input logic [NM-1:0] req, input logic [MW-1:0] last);
    logic [MW-1:0] pick = last;
    for (int k = NM; k >= 1; k--) begin
      automatic int i = (int'(last) + k) % NM;
      if (req[i]) pick = MW'(i);
    end
    return pick;
  endfunction
  function automatic logic [TW-1:0] rr_t(input logic [NT-1:0] req, input logic [TW-1:0] last);
    logic [TW-1:0] pick = last;
    for (int k = NT; k >= 1; k--) begin
      automatic int i = (int'(last) + k) % NT;
      if (req[i]) pick = TW'(i);
    end
    return pick;
  endfunction

  // ---------------------------------------------- internal target-side buses
  logic [NT-1:0]           t_awvalid, t_awready, t_wvalid, t_wready, t_wlast;
  logic [NT-1:0]           t_bvalid, t_bready, t_arvalid, t_arready;
  logic [NT-1:0]           t_rvalid, t_rready, t_rlast;
  ax_t  [NT-1:0]           t_aw, t_ar;
  logic [NT-1:0][SIDW-1:0] t_awid, t_arid, t_bid, t_rid;
  logic [NT-1:0][31:0]     t_wdata, t_rdata;
  logic [NT-1:0][3:0]      t_wstrb;
  logic [NT-1:0][1:0]      t_bresp, t_rresp;

  for (genvar s = 0; s < NS; s++) begin : g_sport
    assign s_awvalid[s] = t_awvalid[s];
    assign s_awid[s]    = t_awid[s];
    assign s_awaddr[s]  = t_aw[s].addr;
    assign s_awlen[s]   = t_aw[s].len;
    assign s_awsize[s]  = t_aw[s].size;
    assign s_awburst[s] = t_aw[s].burst;
    assign t_awready[s] = s_awready[s];
    assign s_wvalid[s]  = t_wvalid[s];
    assign s_wdata[s]   = t_wdata[s];
    assign s_wstrb[s]   = t_wstrb[s];
    assign s_wlast[s]   = t_wlast[s];
    assign t_wready[s]  = s_wready[s];
    assign t_bvalid[s]  = s_bvalid[s];
    assign t_bid[s]     = s_bid[s];
    assign t_bresp[s]   = s_bresp[s];
    assign s_bready[s]  = t_bready[s];
    assign s_arvalid[s] = t_arvalid[s];
    assign s_arid[s]    = t_arid[s];
    assign s_araddr[s]  = t_ar[s].addr;
    assign s_arlen[s]   = t_ar[s].len;
    assign s_arsize[s]  = t_ar[s].size;
    assign s_arburst[s] = t_ar[s].burst;
    assign t_arready[s] = s_arready[s];
    assign t_rvalid[s]  = s_rvalid[s];
    assign t_rid[s]     = s_rid[s];
    assign t_rdata[s]   = s_rdata[s];
    assign t_rresp[s]   = s_rresp[s];
    assign t_rlast[s]   = s_rlast[s];
    assign s_rready[s]  = t_rready[s];
  end

  axi_err_slave #(.IDW(SIDW)) u_err (
    .clk, .rst_n,
    .awvalid(t_awvalid[NS]), .awready(t_awready[NS]), .awid(t_awid[NS]), .awlen(t_aw[NS].len),
    .wvalid(t_wvalid[NS]),   .wready(t_wready[NS]),   .wlast(t_wlast[NS]),
    .bvalid(t_bvalid[NS]),   .bready(t_bready[NS]),   .bid(t_bid[NS]),     .bresp(t_bresp[NS]),
    .arvalid(t_arvalid[NS]), .arready(t_arready[NS]), .arid(t_arid[NS]),   .arlen(t_ar[NS].len),
    .rvalid(t_rvalid[NS]),   .rready(t_rready[NS]),   .rid(t_rid[NS]),     .rdata(t_rdata[NS]),
    .rresp(t_rresp[NS]),     .rlast(t_rlast[NS])
  );

  // ---------------------------------------------- per-master ID bookkeeping
  logic [NM-1:0][NID-1:0][3:0]    wcnt, rcnt;     // outstanding per ID
  logic [NM-1:0][NID-1:0][TW-1:0] wdst, rdst;     // where that ID is outstanding
  logic [NM-1:0][TW-1:0]          aw_dst, ar_dst;

  // outstanding-W bookkeeping, master side: destinations in AW order
  logic [TW-1:0]  wd_q  [NM][OD];
  logic [OW-1:0]  wd_rp [NM], wd_wp [NM];
  logic [OW:0]    wd_n  [NM];
  logic [TW-1:0]  wd_last [NM];                   // most recent destination
  // slave side: which master's burst comes next, in slave AW order
  logic [MW-1:0]  wo_q  [NT][OD];
  logic [OW-1:0]  wo_rp [NT], wo_wp [NT];
  logic [OW:0]    wo_n  [NT];

  // AW decoupling queues
  ax_t            awq   [NT][NM][QD];
  logic [QW-1:0]  awq_n [NT][NM];

  logic [NM-1:0]  aw_hs, w_hs, b_hs, ar_hs, r_hs;
  logic [NM-1:0]  aw_haz, aw_wblk, ar_haz;

  always_comb begin
    for (int m = 0; m < NM; m++) begin
      aw_dst[m]  = decode(m_awaddr[m]);
      ar_dst[m]  = decode(m_araddr[m]);
      aw_haz[m]  = wcnt[m][m_awid[m]] != 0 && wdst[m][m_awid[m]] != aw_dst[m];
      ar_haz[m]  = rcnt[m][m_arid[m]] != 0 && rdst[m][m_arid[m]] != ar_dst[m];
      aw_wblk[m] = W_DEADLOCK_SAFE && wd_n[m] != 0 && wd_last[m] != aw_dst[m];
      m_awready[m] = !aw_haz[m] && !aw_wblk[m] && wcnt[m][m_awid[m]] != 4'hF &&
                     wd_n[m] != (OW+1)'(OD) && awq_n[aw_dst[m]][m] != QW'(QD);
      aw_hs[m]   = m_awvalid[m] && m_awready[m];
    end
    dbg_aw_hazard = m_awvalid & aw_haz;
    dbg_ar_hazard = m_arvalid & ar_haz;
    dbg_aw_wblock = m_awvalid & aw_wblk & ~aw_haz;
  end

  // ---------------------------------------------- AW: queues -> slaves
  logic [NT-1:0]          aw_lock;
  logic [NT-1:0][MW-1:0]  aw_sel, aw_last;
  logic [NT-1:0][MW-1:0]  aw_pick;

  always_comb begin
    for (int t = 0; t < NT; t++) begin
      logic [NM-1:0] req;
      for (int m = 0; m < NM; m++) req[m] = awq_n[t][m] != 0;
      aw_pick[t]   = aw_lock[t] ? aw_sel[t] : rr_m(req, aw_last[t]);
      t_awvalid[t] = (aw_lock[t] || req != 0) && wo_n[t] != (OW+1)'(OD);
      t_aw[t]      = awq[t][aw_pick[t]][0];
      t_awid[t]    = {aw_pick[t], awq[t][aw_pick[t]][0].id};
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      aw_lock <= '0; aw_sel <= '0; aw_last <= '0;
      for (int t = 0; t < NT; t++) for (int m = 0; m < NM; m++) awq_n[t][m] <= '0;
    end else begin
      for (int t = 0; t < NT; t++) begin
        automatic logic pop_t = t_awvalid[t] && t_awready[t];
        if (pop_t) begin
          aw_lock[t] <= 1'b0;
          aw_last[t] <= aw_pick[t];
        end else if (t_awvalid[t]) begin
          aw_lock[t] <= 1'b1;
          aw_sel[t]  <= aw_pick[t];
        end
        for (int m = 0; m < NM; m++) begin
          automatic logic pop  = pop_t && aw_pick[t] == MW'(m);
          automatic logic push = aw_hs[m] && aw_dst[m] == TW'(t);
          if (pop) for (int k = 0; k < QD - 1; k++) awq[t][m][k] <= awq[t][m][k+1];
          if (push)
            awq[t][m][int'(awq_n[t][m]) - int'(pop)] <=
              '{id: m_awid[m], addr: m_awaddr[m], len: m_awlen[m], size: m_awsize[m], burst: m_awburst[m]};
          awq_n[t][m] <= awq_n[t][m] + QW'(push) - QW'(pop);
        end
      end
    end
  end

  // ---------------------------------------------- W routing
  logic [NM-1:0][TW-1:0] wd_head;
  logic [NT-1:0][MW-1:0] wo_head;

  always_comb begin
    for (int t = 0; t < NT; t++) begin
      wo_head[t]  = wo_q[t][wo_rp[t]];
      t_wvalid[t] = 1'b0; t_wdata[t] = '0; t_wstrb[t] = '0; t_wlast[t] = 1'b0;
    end
    for (int m = 0; m < NM; m++) begin
      wd_head[m]  = wd_q[m][wd_rp[m]];
      m_wready[m] = 1'b0;
    end
    for (int t = 0; t < NT; t++) begin
      automatic int m = int'(wo_head[t]);
      if (wo_n[t] != 0 && wd_n[m] != 0 && wd_head[m] == TW'(t)) begin
        t_wvalid[t] = m_wvalid[m];
        t_wdata[t]  = m_wdata[m];
        t_wstrb[t]  = m_wstrb[m];
        t_wlast[t]  = m_wlast[m];
        m_wready[m] = t_wready[t];
      end
    end
    w_hs = m_wvalid & m_wready;
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      for (int m = 0; m < NM; m++) begin wd_rp[m] <= '0; wd_wp[m] <= '0; wd_n[m] <= '0; wd_last[m] <= '0; end
      for (int t = 0; t < NT; t++) begin wo_rp[t] <= '0; wo_wp[t] <= '0; wo_n[t] <= '0; end
    end else begin
      for (int m = 0; m < NM; m++) begin
        automatic logic pop = w_hs[m] && m_wlast[m];
        if (aw_hs[m]) begin
          wd_q[m][wd_wp[m]] <= aw_dst[m];
          wd_wp[m]          <= wd_wp[m] + 1'b1;
          wd_last[m]        <= aw_dst[m];
        end
        if (pop) wd_rp[m] <= wd_rp[m] + 1'b1;
        wd_n[m] <= wd_n[m] + (OW+1)'(aw_hs[m]) - (OW+1)'(pop);
      end
      for (int t = 0; t < NT; t++) begin
        automatic logic push = t_awvalid[t] && t_awready[t];
        automatic logic pop  = t_wvalid[t] && t_wready[t] && t_wlast[t];
        if (push) begin
          wo_q[t][wo_wp[t]] <= aw_pick[t];
          wo_wp[t]          <= wo_wp[t] + 1'b1;
        end
        if (pop) wo_rp[t] <= wo_rp[t] + 1'b1;
        wo_n[t] <= wo_n[t] + (OW+1)'(push) - (OW+1)'(pop);
      end
    end
  end

  // ---------------------------------------------- AR: masters -> slaves
  logic [NT-1:0]          ar_lock;
  logic [NT-1:0][MW-1:0]  ar_sel, ar_last, ar_pick;

  always_comb begin
    m_arready = '0;
    for (int t = 0; t < NT; t++) begin
      logic [NM-1:0] req;
      for (int m = 0; m < NM; m++)
        req[m] = m_arvalid[m] && ar_dst[m] == TW'(t) && !ar_haz[m] && rcnt[m][m_arid[m]] != 4'hF;
      ar_pick[t]   = ar_lock[t] ? ar_sel[t] : rr_m(req, ar_last[t]);
      t_arvalid[t] = ar_lock[t] || req != 0;
      t_ar[t]      = '{id: m_arid[ar_pick[t]], addr: m_araddr[ar_pick[t]], len: m_arlen[ar_pick[t]],
                       size: m_arsize[ar_pick[t]], burst: m_arburst[ar_pick[t]]};
      t_arid[t]    = {ar_pick[t], m_arid[ar_pick[t]]};
      if (t_arvalid[t] && t_arready[t]) m_arready[ar_pick[t]] = 1'b1;
    end
    ar_hs = m_arvalid & m_arready;
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      ar_lock <= '0; ar_sel <= '0; ar_last <= '0;
    end else begin
      for (int t = 0; t < NT; t++) begin
        if (t_arvalid[t] && t_arready[t]) begin
          ar_lock[t] <= 1'b0;
          ar_last[t] <= ar_pick[t];
        end else if (t_arvalid[t]) begin
          ar_lock[t] <= 1'b1;
          ar_sel[t]  <= ar_pick[t];
        end
      end
    end
  end

  // ---------------------------------------------- B: slaves -> masters
  logic [NM-1:0]          b_lock;
  logic [NM-1:0][TW-1:0]  b_sel, b_last, b_pick;

  always_comb begin
    t_bready = '0;
    for (int m = 0; m < NM; m++) begin
      logic [NT-1:0] req;
      for (int t = 0; t < NT; t++) req[t] = t_bvalid[t] && t_bid[t][IDW +: MW] == MW'(m);
      b_pick[m]   = b_lock[m] ? b_sel[m] : rr_t(req, b_last[m]);
      m_bvalid[m] = b_lock[m] || req != 0;
      m_bid[m]    = t_bid[b_pick[m]][IDW-1:0];
      m_bresp[m]  = t_bresp[b_pick[m]];
      if (m_bvalid[m] && m_bready[m]) t_bready[b_pick[m]] = 1'b1;
    end
    b_hs = m_bvalid & m_bready;
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      b_lock <= '0; b_sel <= '0; b_last <= '0;
    end else begin
      for (int m = 0; m < NM; m++) begin
        if (b_hs[m]) begin
          b_lock[m] <= 1'b0;
          b_last[m] <= b_pick[m];
        end else if (m_bvalid[m]) begin
          b_lock[m] <= 1'b1;
          b_sel[m]  <= b_pick[m];
        end
      end
    end
  end

  // ---------------------------------------------- R: slaves -> masters
  logic [NM-1:0]          r_lock;
  logic [NM-1:0][TW-1:0]  r_sel, r_last, r_pick;

  always_comb begin
    t_rready = '0;
    for (int m = 0; m < NM; m++) begin
      logic [NT-1:0] req;
      for (int t = 0; t < NT; t++) req[t] = t_rvalid[t] && t_rid[t][IDW +: MW] == MW'(m);
      r_pick[m]   = r_lock[m] ? r_sel[m] : rr_t(req, r_last[m]);
      m_rvalid[m] = r_lock[m] ? t_rvalid[r_pick[m]] : req != 0;
      m_rid[m]    = t_rid[r_pick[m]][IDW-1:0];
      m_rdata[m]  = t_rdata[r_pick[m]];
      m_rresp[m]  = t_rresp[r_pick[m]];
      m_rlast[m]  = t_rlast[r_pick[m]];
      if (m_rvalid[m] && m_rready[m]) t_rready[r_pick[m]] = 1'b1;
    end
    r_hs = m_rvalid & m_rready;
  end

  // the grant is held from the first beat until RLAST is accepted
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      r_lock <= '0; r_sel <= '0; r_last <= '0;
    end else begin
      for (int m = 0; m < NM; m++) begin
        if (r_hs[m] && m_rlast[m]) begin
          r_lock[m] <= 1'b0;
          r_last[m] <= r_pick[m];
        end else if (m_rvalid[m]) begin
          r_lock[m] <= 1'b1;
          r_sel[m]  <= r_pick[m];
        end
      end
    end
  end

  // ---------------------------------------------- per-ID outstanding counters
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      wcnt <= '0; rcnt <= '0; wdst <= '0; rdst <= '0;
    end else begin
      for (int m = 0; m < NM; m++) begin
        for (int i = 0; i < NID; i++) begin
          automatic logic wi = aw_hs[m] && m_awid[m] == IDW'(i);
          automatic logic wd = b_hs[m] && m_bid[m] == IDW'(i);
          automatic logic ri = ar_hs[m] && m_arid[m] == IDW'(i);
          automatic logic rd = r_hs[m] && m_rlast[m] && m_rid[m] == IDW'(i);
          wcnt[m][i] <= wcnt[m][i] + 4'(wi) - 4'(wd);
          rcnt[m][i] <= rcnt[m][i] + 4'(ri) - 4'(rd);
          if (wi) wdst[m][i] <= aw_dst[m];
          if (ri) rdst[m][i] <= ar_dst[m];
        end
      end
    end
  end
endmodule
