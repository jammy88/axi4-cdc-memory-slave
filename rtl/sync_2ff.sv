// Two-flop synchronizer: brings a signal from another clock domain into clk.
// Only safe for single-bit signals, or multi-bit values where at most one
// bit changes at a time (for example gray-coded pointers).
module sync_2ff #(
  parameter int WIDTH = 1
) (
  input  logic             clk,     // destination clock
  input  logic             rst_n,   // destination-domain reset, active low
  input  logic [WIDTH-1:0] d,       // asynchronous input
  output logic [WIDTH-1:0] q        // synchronized output
);

  logic [WIDTH-1:0] meta;           // first stage: may go metastable

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      meta <= '0;
      q    <= '0;
    end else begin
      meta <= d;
      q    <= meta;                 // second stage: one full cycle to settle
    end
  end

endmodule
