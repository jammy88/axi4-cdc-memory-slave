// Assertions for the CDC bridge, attached with bind so the RTL stays untouched.
//   async_fifo_sva : checks every async_fifo instance (gray pointers, occupancy, full/empty flags)
//   outer axi_sva  : runs the AXI protocol checks again on the clk side of the bridge

module async_fifo_sva #(
  parameter int ADDR_WIDTH = 3
) (
  input logic                wr_clk,
  input logic                wr_rst_n,
  input logic                rd_clk,
  input logic                rd_rst_n,
  input logic [ADDR_WIDTH:0] wr_bin,
  input logic [ADDR_WIDTH:0] rd_bin,
  input logic [ADDR_WIDTH:0] wr_gray,
  input logic [ADDR_WIDTH:0] rd_gray,
  input logic                wr_full,
  input logic                rd_empty,
  input logic                wr_push,
  input logic                rd_pop
);

  localparam logic [ADDR_WIDTH:0] DEPTH = 1 << ADDR_WIDTH;  // same width as the pointers

  // True number of stored words. Pointers carry one extra bit, so the difference
  // wraps correctly; an overflow or underflow shows up as a value above DEPTH.
  // (Sampling the other domain's pointer is fine here: this is a checker, not hardware.)
  logic [ADDR_WIDTH:0] occupancy;
  assign occupancy = wr_bin - rd_bin;

  logic both_out_of_reset;
  assign both_out_of_reset = wr_rst_n && rd_rst_n;

  int unsigned n_fail = 0;

  function automatic void fail(string msg);
    n_fail++;
    $error("SVA %m: %s", msg);
  endfunction

  // 1-2: a gray pointer changes by at most one bit per clock (safe to synchronize)
  a_wr_gray_one_bit: assert property (
    @(posedge wr_clk) disable iff (!wr_rst_n)
    $countones(wr_gray ^ $past(wr_gray)) <= 1
  ) else fail("write gray pointer changed more than one bit");

  a_rd_gray_one_bit: assert property (
    @(posedge rd_clk) disable iff (!rd_rst_n)
    $countones(rd_gray ^ $past(rd_gray)) <= 1
  ) else fail("read gray pointer changed more than one bit");

  // 3-4: never more than DEPTH words (overflow) and never fewer than zero (underflow)
  a_no_overflow: assert property (
    @(posedge wr_clk) disable iff (!both_out_of_reset)
    occupancy <= DEPTH
  ) else fail($sformatf("overflow: occupancy %0d", occupancy));

  a_no_underflow: assert property (
    @(posedge rd_clk) disable iff (!both_out_of_reset)
    occupancy <= DEPTH
  ) else fail($sformatf("underflow: occupancy %0d", occupancy));

  // 5-6: the flags are conservative: a truly full FIFO must report full,
  // a truly empty FIFO must report empty (the reverse may lag by a few cycles)
  a_full_flag: assert property (
    @(posedge wr_clk) disable iff (!both_out_of_reset)
    (occupancy == DEPTH) |-> wr_full
  ) else fail("FIFO is full but wr_full is low");

  a_empty_flag: assert property (
    @(posedge rd_clk) disable iff (!both_out_of_reset)
    (occupancy == 0) |-> rd_empty
  ) else fail("FIFO is empty but rd_empty is low");

  // How often the interesting conditions really happened
  // counted on wr_clk
  int unsigned hit_full;
  int unsigned hit_push;
  // counted on rd_clk
  int unsigned hit_empty;
  int unsigned hit_pop;
  logic        counting_wr;
  logic        counting_rd;

  always_ff @(posedge wr_clk) begin
    counting_wr <= 1'b1;
    if (counting_wr !== 1'b1) begin
      hit_full <= 0;  hit_push <= 0;
    end else begin
      if (wr_push)                                hit_push <= hit_push + 1;
      if (both_out_of_reset && occupancy == DEPTH) hit_full <= hit_full + 1;
    end
  end

  always_ff @(posedge rd_clk) begin
    counting_rd <= 1'b1;
    if (counting_rd !== 1'b1) begin
      hit_empty <= 0;  hit_pop <= 0;
    end else begin
      if (rd_pop)                              hit_pop   <= hit_pop + 1;
      if (both_out_of_reset && occupancy == 0) hit_empty <= hit_empty + 1;
    end
  end

  final $display("FIFO hits %m: pushes %0d, pops %0d, full cycles %0d, empty cycles %0d",
                 hit_push, hit_pop, hit_full, hit_empty);

endmodule

// Every async_fifo gets a checker; .* picks up its internal pointer signals by name
bind async_fifo async_fifo_sva #(.ADDR_WIDTH(ADDR_WIDTH)) u_fifo_sva (.*);

// Protocol checks on the clk side of the bridge. WLAST position is not checked here:
// W may be accepted before AW on this side, and the same beats are checked inside.
bind axi4_mem_slave_cdc axi_sva #(.NAME("bridge (clk)"), .CHECK_WLAST(1'b0)) u_sva_outer (.*);
