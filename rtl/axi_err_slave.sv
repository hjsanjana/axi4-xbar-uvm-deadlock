// -----------------------------------------------------------------------------
// axi_err_slave: default slave for unmapped addresses. Takes every write burst
// (data dropped) and answers DECERR. Reads return len+1 beats of DECERR.
// Responses come back in request order.
// -----------------------------------------------------------------------------
module axi_err_slave #(
  parameter int IDW = 5,
  parameter int D   = 4
) (
  input  logic           clk, rst_n,
  input  logic           awvalid, output logic awready,
  input  logic [IDW-1:0] awid,
  input  logic [7:0]     awlen,
  input  logic           wvalid,  output logic wready,
  input  logic           wlast,
  output logic           bvalid,  input  logic bready,
  output logic [IDW-1:0] bid,
  output logic [1:0]     bresp,
  input  logic           arvalid, output logic arready,
  input  logic [IDW-1:0] arid,
  input  logic [7:0]     arlen,
  output logic           rvalid,  input  logic rready,
  output logic [IDW-1:0] rid,
  output logic [31:0]    rdata,
  output logic [1:0]     rresp,
  output logic           rlast
);
  localparam int PW = $clog2(D);
  logic [IDW-1:0] aq [D], bq [D];
  logic [IDW-1:0] rq_id [D];
  logic [7:0]     rq_len [D];
  logic [PW-1:0]  aq_rp, aq_wp, bq_rp, bq_wp, rq_rp, rq_wp;
  logic [PW:0]    aq_n, bq_n, rq_n;
  logic [7:0]     rbeat;

  assign awready = aq_n != (PW+1)'(D);
  assign wready  = aq_n != 0 && bq_n != (PW+1)'(D);
  assign bvalid  = bq_n != 0;
  assign bid     = bq[bq_rp];
  assign bresp   = axi_pkg::RESP_DECERR;
  assign arready = rq_n != (PW+1)'(D);
  assign rvalid  = rq_n != 0;
  assign rid     = rq_id[rq_rp];
  assign rdata   = 32'h0;
  assign rresp   = axi_pkg::RESP_DECERR;
  assign rlast   = rbeat == rq_len[rq_rp];

  wire aw_hs = awvalid && awready;
  wire wl_hs = wvalid && wready && wlast;
  wire b_hs  = bvalid && bready;
  wire ar_hs = arvalid && arready;
  wire r_hs  = rvalid && rready;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      aq_rp <= '0; aq_wp <= '0; aq_n <= '0;
      bq_rp <= '0; bq_wp <= '0; bq_n <= '0;
      rq_rp <= '0; rq_wp <= '0; rq_n <= '0; rbeat <= '0;
    end else begin
      if (aw_hs) begin aq[aq_wp] <= awid; aq_wp <= aq_wp + 1'b1; end
      if (wl_hs) begin
        aq_rp <= aq_rp + 1'b1;
        bq[bq_wp] <= aq[aq_rp]; bq_wp <= bq_wp + 1'b1;
      end
      if (b_hs) bq_rp <= bq_rp + 1'b1;
      aq_n <= aq_n + (PW+1)'(aw_hs) - (PW+1)'(wl_hs);
      bq_n <= bq_n + (PW+1)'(wl_hs) - (PW+1)'(b_hs);
      if (ar_hs) begin rq_id[rq_wp] <= arid; rq_len[rq_wp] <= arlen; rq_wp <= rq_wp + 1'b1; end
      if (r_hs) begin
        if (rlast) begin rbeat <= '0; rq_rp <= rq_rp + 1'b1; end
        else rbeat <= rbeat + 1'b1;
      end
      rq_n <= rq_n + (PW+1)'(ar_hs) - (PW+1)'(r_hs && rlast);
    end
  end
endmodule
