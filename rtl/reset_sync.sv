// Reset synchronizer: asynchronous assert, synchronous deassert.
// Reset reaches the domain immediately, but is released only on a clk edge,
// so every flop in the domain leaves reset in the same cycle.
module reset_sync (
  input  logic clk,          // clock of the domain being reset
  input  logic arst_n,       // raw asynchronous reset, active low
  output logic rst_n         // reset for this domain, active low
);

  logic meta;

  always_ff @(posedge clk or negedge arst_n) begin
    if (!arst_n) begin
      meta  <= 1'b0;
      rst_n <= 1'b0;
    end else begin
      meta  <= 1'b1;         // a constant 1 shifts in after reset is released
      rst_n <= meta;
    end
  end

endmodule
