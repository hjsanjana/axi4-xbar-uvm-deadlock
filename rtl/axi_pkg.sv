// -----------------------------------------------------------------------------
// axi_pkg: AXI4 constants and the burst address calculation shared by the
// memory slaves (and mirrored by the UVM reference model).
// -----------------------------------------------------------------------------
package axi_pkg;
  localparam logic [1:0] BURST_FIXED = 2'b00, BURST_INCR = 2'b01, BURST_WRAP = 2'b10;
  localparam logic [1:0] RESP_OKAY = 2'b00, RESP_EXOKAY = 2'b01, RESP_SLVERR = 2'b10, RESP_DECERR = 2'b11;

  // address of beat n of a burst (AXI4 spec A3.4.1)
  function automatic logic [31:0] beat_addr(input logic [31:0] start, input logic [2:0] size,
                                            input logic [7:0] len, input logic [1:0] burst,
                                            input logic [7:0] n);
    logic [31:0] bytes, aligned, total, lower;
    bytes   = 32'd1 << size;
    aligned = start & ~(bytes - 1);
    case (burst)
      BURST_FIXED: return start;
      BURST_WRAP: begin
        total = bytes * (32'(len) + 1);
        lower = start & ~(total - 1);
        return lower + ((start - lower + 32'(n) * bytes) & (total - 1));
      end
      default: return (n == 0) ? start : aligned + 32'(n) * bytes;
    endcase
  endfunction
endpackage
