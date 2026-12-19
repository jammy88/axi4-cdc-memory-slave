// Behavioral SRAM model: 1 write port + 1 read port, synchronous read,
// per-byte write enable. Not synthesizable as-is (sim-only initialization).
module sram_1r1w #(
  parameter int ADDR_W = 12,  // word address width -> 2**ADDR_W words
  parameter int DATA_W = 32   // data width in bits
) (
  input  logic                clk,
  // Write port
  input  logic                wr_en,
  input  logic [ADDR_W-1:0]   wr_addr,
  input  logic [DATA_W-1:0]   wr_data,
  input  logic [DATA_W/8-1:0] wr_strb,  // one bit per byte lane
  // Read port
  input  logic                rd_en,
  input  logic [ADDR_W-1:0]   rd_addr,
  output logic [DATA_W-1:0]   rd_data   // valid one cycle after rd_en
);

  localparam int DEPTH  = 1 << ADDR_W;
  localparam int STRB_W = DATA_W / 8;

  logic [DATA_W-1:0] mem [0:DEPTH-1];

  // Simulation only: unwritten locations read as 0
  initial begin
    for (int i = 0; i < DEPTH; i++) mem[i] = '0;
  end

  // always @ (not always_ff) because mem is also written by the initial block
  always @(posedge clk) begin
    // Write: only byte lanes with strb = 1 are updated
    if (wr_en) begin
      for (int b = 0; b < STRB_W; b++) begin
        if (wr_strb[b]) mem[wr_addr][8*b +: 8] <= wr_data[8*b +: 8];
      end
    end
    // Synchronous read: a same-cycle write to the same address returns old data
    if (rd_en) rd_data <= mem[rd_addr];
  end

endmodule
