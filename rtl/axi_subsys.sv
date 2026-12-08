// -----------------------------------------------------------------------------
// axi_subsys: the DUT. A 2-master x 2-slave AXI4 crossbar driving two
// out-of-order memory slaves, plus the crossbar's internal DECERR slave.
//
//   0x0000_0000 - 0x0000_FFFF  mem0
//   0x0001_0000 - 0x0001_FFFF  mem1
//   anything else              DECERR
//
// The slave-side buses are ports too, so the testbench can watch them.
// -----------------------------------------------------------------------------
module axi_subsys #(
  parameter int NM  = 2,
  parameter int NS  = 2,
  parameter int IDW = 4,
  parameter bit W_DEADLOCK_SAFE = 1'b1,
  localparam int SIDW = IDW + $clog2(NM)
) (
  input  logic                    clk, rst_n,
  input  logic [6:0]              slv_stall,
  input  logic [3:0]              slv_aw_cap,
  // masters
  input  logic [NM-1:0]           m_awvalid, output logic [NM-1:0] m_awready,
  input  logic [NM-1:0][IDW-1:0]  m_awid,
  input  logic [NM-1:0][31:0]     m_awaddr,
  input  logic [NM-1:0][7:0]      m_awlen,
  input  logic [NM-1:0][2:0]      m_awsize,
  input  logic [NM-1:0][1:0]      m_awburst,
  input  logic [NM-1:0]           m_wvalid,  output logic [NM-1:0] m_wready,
  input  logic [NM-1:0][31:0]     m_wdata,
  input  logic [NM-1:0][3:0]      m_wstrb,
  input  logic [NM-1:0]           m_wlast,
  output logic [NM-1:0]           m_bvalid,  input  logic [NM-1:0] m_bready,
  output logic [NM-1:0][IDW-1:0]  m_bid,
  output logic [NM-1:0][1:0]      m_bresp,
  input  logic [NM-1:0]           m_arvalid, output logic [NM-1:0] m_arready,
  input  logic [NM-1:0][IDW-1:0]  m_arid,
  input  logic [NM-1:0][31:0]     m_araddr,
  input  logic [NM-1:0][7:0]      m_arlen,
  input  logic [NM-1:0][2:0]      m_arsize,
  input  logic [NM-1:0][1:0]      m_arburst,
  output logic [NM-1:0]           m_rvalid,  input  logic [NM-1:0] m_rready,
  output logic [NM-1:0][IDW-1:0]  m_rid,
  output logic [NM-1:0][31:0]     m_rdata,
  output logic [NM-1:0][1:0]      m_rresp,
  output logic [NM-1:0]           m_rlast,
  // slave-side buses (observation only)
  output logic [NS-1:0]           s_awvalid, s_awready,
  output logic [NS-1:0][SIDW-1:0] s_awid,
  output logic [NS-1:0][31:0]     s_awaddr,
  output logic [NS-1:0][7:0]      s_awlen,
  output logic [NS-1:0][2:0]      s_awsize,
  output logic [NS-1:0][1:0]      s_awburst,
  output logic [NS-1:0]           s_wvalid, s_wready,
  output logic [NS-1:0][31:0]     s_wdata,
  output logic [NS-1:0][3:0]      s_wstrb,
  output logic [NS-1:0]           s_wlast,
  output logic [NS-1:0]           s_bvalid, s_bready,
  output logic [NS-1:0][SIDW-1:0] s_bid,
  output logic [NS-1:0][1:0]      s_bresp,
  output logic [NS-1:0]           s_arvalid, s_arready,
  output logic [NS-1:0][SIDW-1:0] s_arid,
  output logic [NS-1:0][31:0]     s_araddr,
  output logic [NS-1:0][7:0]      s_arlen,
  output logic [NS-1:0][2:0]      s_arsize,
  output logic [NS-1:0][1:0]      s_arburst,
  output logic [NS-1:0]           s_rvalid, s_rready,
  output logic [NS-1:0][SIDW-1:0] s_rid,
  output logic [NS-1:0][31:0]     s_rdata,
  output logic [NS-1:0][1:0]      s_rresp,
  output logic [NS-1:0]           s_rlast,
  output logic [NM-1:0]           dbg_aw_hazard, dbg_ar_hazard, dbg_aw_wblock
);
  axi_xbar #(.NM(NM), .NS(NS), .IDW(IDW), .W_DEADLOCK_SAFE(W_DEADLOCK_SAFE)) u_xbar (.*);

  for (genvar s = 0; s < NS; s++) begin : g_mem
    axi_mem_slave #(.IDW(SIDW), .SEED(32'h1D2C_3B4A ^ (32'(s) * 32'h9E37_79B9))) u_mem (
      .clk, .rst_n, .stall(slv_stall), .aw_cap(slv_aw_cap),
      .awvalid(s_awvalid[s]), .awready(s_awready[s]), .awid(s_awid[s]), .awaddr(s_awaddr[s]),
      .awlen(s_awlen[s]), .awsize(s_awsize[s]), .awburst(s_awburst[s]),
      .wvalid(s_wvalid[s]), .wready(s_wready[s]), .wdata(s_wdata[s]), .wstrb(s_wstrb[s]),
      .wlast(s_wlast[s]),
      .bvalid(s_bvalid[s]), .bready(s_bready[s]), .bid(s_bid[s]), .bresp(s_bresp[s]),
      .arvalid(s_arvalid[s]), .arready(s_arready[s]), .arid(s_arid[s]), .araddr(s_araddr[s]),
      .arlen(s_arlen[s]), .arsize(s_arsize[s]), .arburst(s_arburst[s]),
      .rvalid(s_rvalid[s]), .rready(s_rready[s]), .rid(s_rid[s]), .rdata(s_rdata[s]),
      .rresp(s_rresp[s]), .rlast(s_rlast[s])
    );
  end
endmodule
