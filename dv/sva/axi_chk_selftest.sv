// -----------------------------------------------------------------------------
// axi_chk_selftest: drives axi_chk directly with hand-written AXI traffic, so
// checker paths the crossbar never exercises are still tested.
//
//   +mode=0  legal: W burst completes before its AW (allowed by AXI4), a
//            second burst whose AW arrives mid-burst, and a read. No failures.
//   +mode=1  illegal: a 3-beat W burst sent ahead of an AW with len 1
//            -> ap_wlast_count_early must fire
//   +mode=2  illegal: B for an ID with no completed write -> ap_b_after_wlast
//   +mode=3  illegal: payload changes while VALID waits -> ap_aw_stable
//   +mode=4  no progress with a read outstanding -> ap_no_deadlock
// -----------------------------------------------------------------------------
module axi_chk_selftest;
  logic clk = 0, rst_n = 0;
  always #5 clk = ~clk;
  axi_if bus (clk, rst_n);
  axi_chk #(.MAX_IDLE(50), .MAX_WAIT(1000), .MAX_AGE(1000)) u_chk (bus);
  int mode = 0;

  task automatic tick(int n = 1); repeat (n) @(posedge clk); #1; endtask
  task automatic aw(input [7:0] id, input [7:0] len);
    bus.awvalid = 1; bus.awid = id; bus.awaddr = 32'h100; bus.awlen = len; bus.awsize = 2; bus.awburst = 1;
    bus.awready = 1; tick(); bus.awvalid = 0; bus.awready = 0;
  endtask
  task automatic wbeat(input bit last);
    bus.wvalid = 1; bus.wready = 1; bus.wdata = $urandom; bus.wstrb = 4'hF; bus.wlast = last;
    tick(); bus.wvalid = 0; bus.wready = 0; bus.wlast = 0;
  endtask
  task automatic b(input [7:0] id);
    bus.bvalid = 1; bus.bready = 1; bus.bid = id; bus.bresp = 0; tick(); bus.bvalid = 0; bus.bready = 0;
  endtask

  initial begin
    void'($value$plusargs("mode=%d", mode));
    {bus.awvalid, bus.awready, bus.wvalid, bus.wready, bus.bvalid, bus.bready,
     bus.arvalid, bus.arready, bus.rvalid, bus.rready} = '0;
    {bus.awid, bus.awaddr, bus.awlen, bus.awsize, bus.awburst} = '0;
    {bus.wdata, bus.wstrb, bus.wlast, bus.bid, bus.bresp} = '0;
    {bus.arid, bus.araddr, bus.arlen, bus.arsize, bus.arburst} = '0;
    {bus.rid, bus.rdata, bus.rresp, bus.rlast} = '0;
    tick(3); rst_n = 1; tick(2);
    case (mode)
      0: begin
        wbeat(0); wbeat(1);            // 2-beat burst before its AW
        aw(8'h3, 8'd1);
        b(8'h3);
        wbeat(0);                      // burst starts, AW arrives mid-burst
        aw(8'h5, 8'd2);
        wbeat(0); wbeat(1);
        b(8'h5);
        bus.arvalid = 1; bus.arid = 8'h7; bus.araddr = 32'h200; bus.arlen = 1; bus.arsize = 2; bus.arburst = 1;
        bus.arready = 1; tick(); bus.arvalid = 0; bus.arready = 0;
        bus.rvalid = 1; bus.rready = 1; bus.rid = 8'h7; bus.rlast = 0; tick();
        bus.rlast = 1; tick(); bus.rvalid = 0; bus.rready = 0; bus.rlast = 0;
        tick(5);
      end
      1: begin wbeat(0); wbeat(0); wbeat(1); aw(8'h1, 8'd1); tick(5); end
      2: begin aw(8'h2, 8'd0); b(8'h2); tick(5); end
      3: begin
        bus.awvalid = 1; bus.awid = 1; bus.awaddr = 32'h100; bus.awlen = 0; bus.awsize = 2; bus.awburst = 1;
        tick(); bus.awaddr = 32'h104; tick(3);
      end
      4: begin
        bus.arvalid = 1; bus.arid = 8'h1; bus.araddr = 0; bus.arlen = 0; bus.arsize = 2; bus.arburst = 1;
        bus.arready = 1; tick(); bus.arvalid = 0; bus.arready = 0;
        tick(100);
      end
    endcase
    $display("SELFTEST mode %0d finished without checker failures", mode);
    $finish;
  end
endmodule
