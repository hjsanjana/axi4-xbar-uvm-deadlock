// -----------------------------------------------------------------------------
// tb_top: AXI4 2x2 crossbar subsystem + UVM environment + SVA checkers
//   +define+XBAR_UNSAFE builds the crossbar with W_DEADLOCK_SAFE = 0
// -----------------------------------------------------------------------------
`include "uvm_macros.svh"

package axi_tb_pkg;
  import uvm_pkg::*;
  `include "axi_env.svh"
  `include "axi_seqs.svh"
  `include "axi_tests.svh"
endpackage : axi_tb_pkg

module tb_top;
  import uvm_pkg::*;
  import axi_tb_pkg::*;
  localparam int IDW = 4;
`ifdef XBAR_UNSAFE
  localparam bit SAFE = 1'b0;
`else
  localparam bit SAFE = 1'b1;
`endif

  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;
  initial begin
    repeat (5) @(posedge clk);
    rst_n <= 1'b1;
  end

  axi_if      m_bus [2] (clk, rst_n);
  axi_if      s_bus [2] (clk, rst_n);
  xbar_dbg_if dbg (clk, rst_n);
  initial begin dbg.slv_stall = 7'd24; dbg.slv_aw_cap = 4'd8; end

  // packed DUT-side buses
  logic [1:0]          m_awvalid, m_awready, m_wvalid, m_wready, m_wlast, m_bvalid, m_bready;
  logic [1:0]          m_arvalid, m_arready, m_rvalid, m_rready, m_rlast;
  logic [1:0][IDW-1:0] m_awid, m_bid, m_arid, m_rid;
  logic [1:0][31:0]    m_awaddr, m_wdata, m_araddr, m_rdata;
  logic [1:0][7:0]     m_awlen, m_arlen;
  logic [1:0][2:0]     m_awsize, m_arsize;
  logic [1:0][1:0]     m_awburst, m_arburst, m_bresp, m_rresp;
  logic [1:0][3:0]     m_wstrb;
  logic [1:0]          s_awvalid, s_awready, s_wvalid, s_wready, s_wlast, s_bvalid, s_bready;
  logic [1:0]          s_arvalid, s_arready, s_rvalid, s_rready, s_rlast;
  logic [1:0][IDW:0]   s_awid, s_bid, s_arid, s_rid;
  logic [1:0][31:0]    s_awaddr, s_wdata, s_araddr, s_rdata;
  logic [1:0][7:0]     s_awlen, s_arlen;
  logic [1:0][2:0]     s_awsize, s_arsize;
  logic [1:0][1:0]     s_awburst, s_arburst, s_bresp, s_rresp;
  logic [1:0][3:0]     s_wstrb;

  for (genvar i = 0; i < 2; i++) begin : g_conn
    assign m_awvalid[i] = m_bus[i].awvalid;  assign m_bus[i].awready = m_awready[i];
    assign m_awid[i]    = m_bus[i].awid[IDW-1:0];
    assign m_awaddr[i]  = m_bus[i].awaddr;   assign m_awlen[i]   = m_bus[i].awlen;
    assign m_awsize[i]  = m_bus[i].awsize;   assign m_awburst[i] = m_bus[i].awburst;
    assign m_wvalid[i]  = m_bus[i].wvalid;   assign m_bus[i].wready = m_wready[i];
    assign m_wdata[i]   = m_bus[i].wdata;    assign m_wstrb[i]   = m_bus[i].wstrb;
    assign m_wlast[i]   = m_bus[i].wlast;
    assign m_bus[i].bvalid = m_bvalid[i];    assign m_bready[i]  = m_bus[i].bready;
    assign m_bus[i].bid    = 8'(m_bid[i]);   assign m_bus[i].bresp = m_bresp[i];
    assign m_arvalid[i] = m_bus[i].arvalid;  assign m_bus[i].arready = m_arready[i];
    assign m_arid[i]    = m_bus[i].arid[IDW-1:0];
    assign m_araddr[i]  = m_bus[i].araddr;   assign m_arlen[i]   = m_bus[i].arlen;
    assign m_arsize[i]  = m_bus[i].arsize;   assign m_arburst[i] = m_bus[i].arburst;
    assign m_bus[i].rvalid = m_rvalid[i];    assign m_rready[i]  = m_bus[i].rready;
    assign m_bus[i].rid    = 8'(m_rid[i]);   assign m_bus[i].rdata = m_rdata[i];
    assign m_bus[i].rresp  = m_rresp[i];     assign m_bus[i].rlast = m_rlast[i];

    // slave side: observation only
    assign s_bus[i].awvalid = s_awvalid[i];  assign s_bus[i].awready = s_awready[i];
    assign s_bus[i].awid    = 8'(s_awid[i]); assign s_bus[i].awaddr  = s_awaddr[i];
    assign s_bus[i].awlen   = s_awlen[i];    assign s_bus[i].awsize  = s_awsize[i];
    assign s_bus[i].awburst = s_awburst[i];
    assign s_bus[i].wvalid  = s_wvalid[i];   assign s_bus[i].wready  = s_wready[i];
    assign s_bus[i].wdata   = s_wdata[i];    assign s_bus[i].wstrb   = s_wstrb[i];
    assign s_bus[i].wlast   = s_wlast[i];
    assign s_bus[i].bvalid  = s_bvalid[i];   assign s_bus[i].bready  = s_bready[i];
    assign s_bus[i].bid     = 8'(s_bid[i]);  assign s_bus[i].bresp   = s_bresp[i];
    assign s_bus[i].arvalid = s_arvalid[i];  assign s_bus[i].arready = s_arready[i];
    assign s_bus[i].arid    = 8'(s_arid[i]); assign s_bus[i].araddr  = s_araddr[i];
    assign s_bus[i].arlen   = s_arlen[i];    assign s_bus[i].arsize  = s_arsize[i];
    assign s_bus[i].arburst = s_arburst[i];
    assign s_bus[i].rvalid  = s_rvalid[i];   assign s_bus[i].rready  = s_rready[i];
    assign s_bus[i].rid     = 8'(s_rid[i]);  assign s_bus[i].rdata   = s_rdata[i];
    assign s_bus[i].rresp   = s_rresp[i];    assign s_bus[i].rlast   = s_rlast[i];

    axi_chk u_chk_m (m_bus[i]);
    axi_chk u_chk_s (s_bus[i]);
  end

  axi_subsys #(.NM(2), .NS(2), .IDW(IDW), .W_DEADLOCK_SAFE(SAFE)) dut (
    .clk, .rst_n, .slv_stall(dbg.slv_stall), .slv_aw_cap(dbg.slv_aw_cap),
    .m_awvalid, .m_awready, .m_awid, .m_awaddr, .m_awlen, .m_awsize, .m_awburst,
    .m_wvalid, .m_wready, .m_wdata, .m_wstrb, .m_wlast,
    .m_bvalid, .m_bready, .m_bid, .m_bresp,
    .m_arvalid, .m_arready, .m_arid, .m_araddr, .m_arlen, .m_arsize, .m_arburst,
    .m_rvalid, .m_rready, .m_rid, .m_rdata, .m_rresp, .m_rlast,
    .s_awvalid, .s_awready, .s_awid, .s_awaddr, .s_awlen, .s_awsize, .s_awburst,
    .s_wvalid, .s_wready, .s_wdata, .s_wstrb, .s_wlast,
    .s_bvalid, .s_bready, .s_bid, .s_bresp,
    .s_arvalid, .s_arready, .s_arid, .s_araddr, .s_arlen, .s_arsize, .s_arburst,
    .s_rvalid, .s_rready, .s_rid, .s_rdata, .s_rresp, .s_rlast,
    .dbg_aw_hazard(dbg.aw_hazard), .dbg_ar_hazard(dbg.ar_hazard), .dbg_aw_wblock(dbg.aw_wblock)
  );

  // Deadlock diagnosis. When nothing has moved on any port for 1900 cycles
  // (just before ap_no_deadlock fires at 2000), print the W-channel wait-for
  // graph from the crossbar's own bookkeeping:
  //   master m -> slave t   : m's next W burst must go to t
  //   slave t  -> master m  : t accepts W only from m next
  int unsigned stuck = 0;
  wire any_hs = |{m_awvalid & m_awready, m_wvalid & m_wready, m_bvalid & m_bready,
                  m_arvalid & m_arready, m_rvalid & m_rready,
                  s_awvalid & s_awready, s_wvalid & s_wready, s_bvalid & s_bready,
                  s_arvalid & s_arready, s_rvalid & s_rready};
  always @(posedge clk) if (rst_n) begin
    stuck = any_hs ? 0 : stuck + 1;
    if (stuck == 1900 && dut.u_xbar.wd_n[0] + dut.u_xbar.wd_n[1] != 0) begin
      int m, hops;
      string path;
      $display("[WAIT-FOR] no handshake for %0d cycles; W-channel wait-for graph:", stuck);
      for (int i = 0; i < 2; i++)
        if (dut.u_xbar.wd_n[i] != 0)
          $display("[WAIT-FOR]   master %0d owes W data to %s (%0d bursts pending)", i,
                   dut.u_xbar.wd_head[i] == 2 ? "DECERR" : $sformatf("mem%0d", dut.u_xbar.wd_head[i]),
                   dut.u_xbar.wd_n[i]);
      for (int t = 0; t < 3; t++)
        if (dut.u_xbar.wo_n[t] != 0)
          $display("[WAIT-FOR]   %s takes W only from master %0d next",
                   t == 2 ? "DECERR" : $sformatf("mem%0d", t), dut.u_xbar.wo_head[t]);
      m = 0; hops = 0; path = "master 0";
      while (hops < 4 && dut.u_xbar.wd_n[m] != 0 && dut.u_xbar.wo_n[dut.u_xbar.wd_head[m]] != 0) begin
        automatic int t = dut.u_xbar.wd_head[m];
        m = dut.u_xbar.wo_head[t];
        path = {path, $sformatf(" -> mem%0d -> master %0d", t, m)};
        hops++;
        if (m == 0) break;
      end
      if (hops > 0 && m == 0) $display("[WAIT-FOR]   CYCLE: %s", path);
    end
  end

  initial begin
    uvm_config_db#(virtual axi_if)::set(null, "*", "m0_vif", m_bus[0]);
    uvm_config_db#(virtual axi_if)::set(null, "*", "m1_vif", m_bus[1]);
    uvm_config_db#(virtual axi_if)::set(null, "*", "s0_vif", s_bus[0]);
    uvm_config_db#(virtual axi_if)::set(null, "*", "s1_vif", s_bus[1]);
    uvm_config_db#(virtual xbar_dbg_if)::set(null, "*", "dbg_vif", dbg);
    run_test();
  end
endmodule
