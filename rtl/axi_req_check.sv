// Combinational legality check of one AXI request (AW or AR), 4 bytes per beat.
// legal = 0: the slave answers SLVERR and must not touch the memory.
module axi_req_check
  import axi_pkg::*;
(
  input  logic [15:0] addr,    // AxADDR
  input  logic [7:0]  len,     // AxLEN: number of beats - 1
  input  logic [2:0]  size,    // AxSIZE: bytes per beat = 2**size
  input  logic [1:0]  burst,   // AxBURST
  output logic        legal
);

  localparam logic [16:0] MEM_LAST = 17'h03FFF;   // last byte address of the 16 KB SRAM

  logic [16:0] last_addr;      // address of the last beat (17 bits: the sum cannot overflow)
  logic        size_ok;
  logic        len_ok;
  logic        burst_ok;
  logic        align_ok;
  logic        wrap_ok;
  logic        range_ok;
  logic        same_4kb;

  assign size_ok  = (size == 3'd2);                  // full 4-byte beats only
  assign len_ok   = (len <= 8'd15);                  // at most 16 beats
  assign burst_ok = (burst != 2'b11);                // 2'b11 is reserved
  assign align_ok = (addr[1:0] == 2'b00);            // 4-byte aligned start
  // WRAP: 2, 4, 8 or 16 beats
  assign wrap_ok  = (burst != BURST_WRAP) ||
                    (len == 8'd1) || (len == 8'd3) || (len == 8'd7) || (len == 8'd15);

  // Only INCR moves past the start address: last beat = start + 4 * len
  assign last_addr = (burst == BURST_INCR) ? ({1'b0, addr} + {7'b0, len, 2'b00})
                                           : {1'b0, addr};

  assign range_ok = (last_addr <= MEM_LAST);                  // every beat inside the SRAM
  assign same_4kb = (last_addr[16:12] == {1'b0, addr[15:12]}); // first and last beat in one 4 KB block

  assign legal = size_ok && len_ok && burst_ok && align_ok && wrap_ok && range_ok && same_4kb;

endmodule
