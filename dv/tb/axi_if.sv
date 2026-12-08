// -----------------------------------------------------------------------------
// axi_if: one AXI4 port (32-bit address/data). IDs are 8 bits here, so the
// same interface serves the 4-bit master ports and the 5-bit slave ports.
// -----------------------------------------------------------------------------
interface axi_if (input logic clk, input logic rst_n);
  logic       awvalid, awready;
  logic [7:0] awid;
  logic [31:0] awaddr;
  logic [7:0] awlen;
  logic [2:0] awsize;
  logic [1:0] awburst;
  logic       wvalid, wready;
  logic [31:0] wdata;
  logic [3:0] wstrb;
  logic       wlast;
  logic       bvalid, bready;
  logic [7:0] bid;
  logic [1:0] bresp;
  logic       arvalid, arready;
  logic [7:0] arid;
  logic [31:0] araddr;
  logic [7:0] arlen;
  logic [2:0] arsize;
  logic [1:0] arburst;
  logic       rvalid, rready;
  logic [7:0] rid;
  logic [31:0] rdata;
  logic [1:0] rresp;
  logic       rlast;

  // master-side driver
  clocking mdrv @(posedge clk);
    default input #1step output #0.1;
    input  rst_n, awready, wready, bvalid, bid, bresp, arready, rvalid, rid, rdata, rresp, rlast;
    output awvalid, awid, awaddr, awlen, awsize, awburst, wvalid, wdata, wstrb, wlast, bready,
           arvalid, arid, araddr, arlen, arsize, arburst, rready;
  endclocking

  clocking mon @(posedge clk);
    default input #1step;
    input rst_n, awvalid, awready, awid, awaddr, awlen, awsize, awburst,
          wvalid, wready, wdata, wstrb, wlast, bvalid, bready, bid, bresp,
          arvalid, arready, arid, araddr, arlen, arsize, arburst,
          rvalid, rready, rid, rdata, rresp, rlast;
  endclocking
endinterface

// crossbar debug + slave throttle knob
interface xbar_dbg_if (input logic clk, input logic rst_n);
  logic [1:0] aw_hazard, ar_hazard, aw_wblock;
  logic [6:0] slv_stall;
  logic [3:0] slv_aw_cap;
  clocking mon @(posedge clk);
    default input #1step;
    input aw_hazard, ar_hazard, aw_wblock;
  endclocking
endinterface
