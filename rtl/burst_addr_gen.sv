// Combinational next-beat address generator for AXI bursts (4 bytes per beat).
// FIXED: address unchanged.  INCR: +4.  WRAP: +4, wrapping at the container boundary.
// Assumes a legal request: for WRAP, len is 1, 3, 7 or 15 (container size is a power of 2).
module burst_addr_gen
  import axi_pkg::*;
(
  input  logic [15:0] addr,       // address of the current beat
  input  logic [3:0]  len,        // AxLEN: number of beats - 1
  input  logic [1:0]  burst,      // AxBURST
  output logic [15:0] next_addr   // address of the next beat
);

  // Container size - 1 = (len + 1) * 4 - 1 = {len, 2'b11}
  logic [15:0] wrap_mask;
  logic [15:0] incr_addr;   // next beat address if no wrap occurs

  assign wrap_mask = {10'b0, len, 2'b11};
  assign incr_addr = addr + 16'd4;

  always_comb begin
    case (burst)
      BURST_INCR:  next_addr = incr_addr;
      // Bits above the container stay; only the low bits increment and wrap
      BURST_WRAP:  next_addr = (addr & ~wrap_mask) | (incr_addr & wrap_mask);
      BURST_FIXED: next_addr = addr;  // same address every beat
      default:     next_addr = addr;  // reserved burst type (rejected as illegal)
    endcase
  end

endmodule
