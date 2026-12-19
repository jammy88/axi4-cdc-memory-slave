// Unit test for async_fifo across several clock ratios.
// Write clock is fixed at 10 ns; read clock sweeps from 4x faster to 4x slower.
// Each ratio sends N_ITEMS numbered words and checks they come out in order.
// Phase 1 writes fast and reads slowly (fills the FIFO), phase 2 the reverse.
`timescale 1ns/1ps

module tb_async_fifo;

  localparam int DATA_WIDTH = 16;
  localparam int ADDR_WIDTH = 3;           // depth 8
  localparam int N_ITEMS    = 600;         // words per clock ratio
  localparam int N_RATIOS   = 7;
  localparam real WR_PERIOD = 10.0;

  // Clocks and resets
  logic wr_clk = 1'b0;
  logic rd_clk = 1'b0;
  logic arst_n = 1'b0;                     // raw reset shared by both domains
  // per-domain synchronized resets
  logic wr_rst_n;
  logic rd_rst_n;
  real  rd_period = 10.0;

  // FIFO ports
  logic                  wr_en = 1'b0;
  logic [DATA_WIDTH-1:0] wr_data = '0;
  logic                  wr_full;
  logic                  rd_en = 1'b0;
  logic [DATA_WIDTH-1:0] rd_data;
  logic                  rd_empty;

  // Test state
  logic running = 1'b0;
  // words accepted / words read
  int   wr_count;
  int   rd_count;
  // push blocked by full / pop blocked by empty
  int   full_hits;
  int   empty_hits;
  int   errors = 0;
  int   ratio_idx;

  always #(WR_PERIOD / 2.0) wr_clk = ~wr_clk;
  initial begin
    #1.3;                                  // phase offset so edges do not line up
    forever #(rd_period / 2.0) rd_clk = ~rd_clk;
  end

  reset_sync u_wr_rst (.clk(wr_clk), .arst_n(arst_n), .rst_n(wr_rst_n));
  reset_sync u_rd_rst (.clk(rd_clk), .arst_n(arst_n), .rst_n(rd_rst_n));

  async_fifo #(.DATA_WIDTH(DATA_WIDTH), .ADDR_WIDTH(ADDR_WIDTH)) dut (
    .wr_clk  (wr_clk),  .wr_rst_n (wr_rst_n), .wr_en (wr_en), .wr_data (wr_data), .wr_full  (wr_full),
    .rd_clk  (rd_clk),  .rd_rst_n (rd_rst_n), .rd_en (rd_en), .rd_data (rd_data), .rd_empty (rd_empty)
  );

  // Read-clock period for each test, write clock fixed at 10 ns
  function automatic real rd_period_of(input int idx);
    case (idx)
      0: return 2.5;    // read 4x faster
      1: return 5.0;    // 2x faster
      2: return 7.0;    // non-integer ratio
      3: return 10.0;   // same frequency, different phase
      4: return 13.0;   // non-integer ratio
      5: return 20.0;   // 2x slower
      default: return 40.0;  // 4x slower
    endcase
  endfunction

  // ---------------- Writer (wr_clk domain) ----------------
  // Inputs change on the falling edge so the FIFO samples them cleanly
  always @(negedge wr_clk) begin
    wr_en   <= running && (wr_count < N_ITEMS) &&
               ($urandom_range(99) < ((wr_count < N_ITEMS / 2) ? 100 : 30));
    wr_data <= wr_count[DATA_WIDTH-1:0];   // word value = its sequence number
  end

  always @(posedge wr_clk) begin
    if (running && wr_en) begin
      if (wr_full) full_hits++;
      else         wr_count++;             // FIFO accepted this word
    end
  end

  // ---------------- Reader (rd_clk domain) ----------------
  always @(negedge rd_clk) begin
    rd_en <= running && ($urandom_range(99) < ((wr_count < N_ITEMS / 2) ? 10 : 100));
  end

  always @(posedge rd_clk) begin
    if (running && rd_en) begin
      if (rd_empty) begin
        empty_hits++;
      end else begin
        if (rd_data !== rd_count[DATA_WIDTH-1:0]) begin
          errors++;
          $display("ERROR ratio %0d: read %0d, expected %0d", ratio_idx, rd_data, rd_count);
        end
        rd_count++;
      end
    end
  end

  // ---------------- Test sequence ----------------
  initial begin
    $display("async_fifo test: depth %0d, %0d words per ratio", 1 << ADDR_WIDTH, N_ITEMS);
    for (ratio_idx = 0; ratio_idx < N_RATIOS; ratio_idx++) begin
      // Reset with the new read clock
      running   = 1'b0;
      arst_n    = 1'b0;
      rd_period = rd_period_of(ratio_idx);
      #100;
      wr_count = 0; rd_count = 0; full_hits = 0; empty_hits = 0;
      arst_n = 1'b1;
      #200;                                  // both reset synchronizers released
      running = 1'b1;

      fork
        wait (rd_count == N_ITEMS);
        begin
          #2000000;
          $display("ERROR ratio %0d: timeout, wrote %0d read %0d", ratio_idx, wr_count, rd_count);
          errors++;
        end
      join_any
      disable fork;

      // Keep reading a little longer: the FIFO must now report empty and return nothing more
      repeat (4) @(posedge rd_clk);
      if (rd_count != N_ITEMS) begin
        errors++;
        $display("ERROR ratio %0d: read %0d words, only %0d were written", ratio_idx, rd_count, N_ITEMS);
      end

      if (full_hits == 0 || empty_hits == 0) begin
        errors++;
        $display("ERROR ratio %0d: full or empty never reached", ratio_idx);
      end
      $display("  wr 10.0 ns : rd %4.1f ns  -> %0d words, full hit %0d, empty hit %0d",
               rd_period, rd_count, full_hits, empty_hits);
    end

    if (errors == 0) $display("ASYNC FIFO TEST PASSED (%0d clock ratios)", N_RATIOS);
    else             $display("ASYNC FIFO TEST FAILED: %0d errors", errors);
    $finish;
  end

endmodule
