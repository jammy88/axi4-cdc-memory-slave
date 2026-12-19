// Asynchronous FIFO with gray-coded pointers.
// Depth is 2**ADDR_WIDTH. Pointers carry one extra bit so full and empty
// can be told apart. Output is first-word fall-through: rd_data is valid
// whenever rd_empty is low, which matches an AXI valid/ready channel.
module async_fifo #(
  parameter int DATA_WIDTH = 32,
  parameter int ADDR_WIDTH = 3       // depth 8; must be >= 2
) (
  // Write side
  input  logic                  wr_clk,
  input  logic                  wr_rst_n,
  input  logic                  wr_en,      // push request; ignored when full
  input  logic [DATA_WIDTH-1:0] wr_data,
  output logic                  wr_full,
  // Read side
  input  logic                  rd_clk,
  input  logic                  rd_rst_n,
  input  logic                  rd_en,      // pop request; ignored when empty
  output logic [DATA_WIDTH-1:0] rd_data,
  output logic                  rd_empty
);

  localparam int DEPTH = 1 << ADDR_WIDTH;

  logic [DATA_WIDTH-1:0] mem [DEPTH];

  // Write-domain signals
  logic [ADDR_WIDTH:0] wr_bin, wr_bin_next;      // binary write pointer
  logic [ADDR_WIDTH:0] wr_gray, wr_gray_next;    // gray write pointer
  logic [ADDR_WIDTH:0] rd_gray_sync;             // read pointer seen in wr_clk
  logic                wr_push;
  logic                wr_full_next;

  // Read-domain signals
  logic [ADDR_WIDTH:0] rd_bin, rd_bin_next;      // binary read pointer
  logic [ADDR_WIDTH:0] rd_gray, rd_gray_next;    // gray read pointer
  logic [ADDR_WIDTH:0] wr_gray_sync;             // write pointer seen in rd_clk
  logic                rd_pop;
  logic                rd_empty_next;

  // ---------------- Write domain ----------------

  assign wr_push      = wr_en && !wr_full;
  assign wr_bin_next  = wr_bin + {{ADDR_WIDTH{1'b0}}, wr_push};
  assign wr_gray_next = (wr_bin_next >> 1) ^ wr_bin_next;

  // Full: write pointer has lapped the read pointer once.
  // In gray code that means the top two bits differ and the rest match.
  assign wr_full_next = (wr_gray_next == {~rd_gray_sync[ADDR_WIDTH:ADDR_WIDTH-1],
                                           rd_gray_sync[ADDR_WIDTH-2:0]});

  always_ff @(posedge wr_clk or negedge wr_rst_n) begin
    if (!wr_rst_n) begin
      wr_bin  <= '0;
      wr_gray <= '0;
      wr_full <= 1'b0;
    end else begin
      wr_bin  <= wr_bin_next;
      wr_gray <= wr_gray_next;
      wr_full <= wr_full_next;
    end
  end

  // Storage is written in the write domain only; no reset needed
  always_ff @(posedge wr_clk) begin
    if (wr_push) mem[wr_bin[ADDR_WIDTH-1:0]] <= wr_data;
  end

  sync_2ff #(.WIDTH(ADDR_WIDTH + 1)) u_sync_rd_ptr (
    .clk   (wr_clk),
    .rst_n (wr_rst_n),
    .d     (rd_gray),
    .q     (rd_gray_sync)
  );

  // ---------------- Read domain ----------------

  assign rd_pop       = rd_en && !rd_empty;
  assign rd_bin_next  = rd_bin + {{ADDR_WIDTH{1'b0}}, rd_pop};
  assign rd_gray_next = (rd_bin_next >> 1) ^ rd_bin_next;

  // Empty: both pointers are equal
  assign rd_empty_next = (rd_gray_next == wr_gray_sync);

  always_ff @(posedge rd_clk or negedge rd_rst_n) begin
    if (!rd_rst_n) begin
      rd_bin   <= '0;
      rd_gray  <= '0;
      rd_empty <= 1'b1;
    end else begin
      rd_bin   <= rd_bin_next;
      rd_gray  <= rd_gray_next;
      rd_empty <= rd_empty_next;
    end
  end

  assign rd_data = mem[rd_bin[ADDR_WIDTH-1:0]];   // first-word fall-through

  sync_2ff #(.WIDTH(ADDR_WIDTH + 1)) u_sync_wr_ptr (
    .clk   (rd_clk),
    .rst_n (rd_rst_n),
    .d     (wr_gray),
    .q     (wr_gray_sync)
  );

endmodule
