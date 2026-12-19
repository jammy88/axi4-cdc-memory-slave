// Directed test for sram_1r1w: full write, partial write (strb), strb = 0.
module tb_sram;
  logic        clk = 0;
  logic        wr_en = 0;
  logic        rd_en = 0;
  logic [11:0] wr_addr = '0;
  logic [11:0] rd_addr = '0;
  logic [31:0] wr_data = '0;
  logic [31:0] rd_data;
  logic [3:0]  wr_strb = '0;
  int          errors = 0;

  always #5 clk = ~clk;  // 10 ns clock period

  sram_1r1w dut (.*);

  // One-cycle write. Inputs change on negedge so posedge sampling is race-free.
  task automatic write_word(input logic [11:0] addr,
                            input logic [31:0] data,
                            input logic [3:0]  strb);
    @(negedge clk);
    wr_en = 1; wr_addr = addr; wr_data = data; wr_strb = strb;
    @(negedge clk);
    wr_en = 0;
  endtask

  // One-cycle read request, then compare after the 1-cycle read latency.
  task automatic read_check(input logic [11:0] addr,
                            input logic [31:0] expected);
    @(negedge clk);
    rd_en = 1; rd_addr = addr;
    @(negedge clk);
    rd_en = 0;
    if (rd_data !== expected) begin  // !== also catches X/Z
      errors++;
      $display("FAIL: addr=%h expected=%h got=%h", addr, expected, rd_data);
    end else begin
      $display("PASS: addr=%h data=%h", addr, rd_data);
    end
  endtask

  initial begin
    $dumpfile("sram.vcd");
    $dumpvars(0, tb_sram);

    read_check (12'h010, 32'h0000_0000);                  // never written -> 0
    write_word (12'h010, 32'hAABBCCDD, 4'b1111);          // full-word write
    read_check (12'h010, 32'hAABBCCDD);
    write_word (12'h010, 32'h11223344, 4'b0101);          // lanes 0 and 2 only
    read_check (12'h010, 32'hAA22CC44);
    write_word (12'h010, 32'hFFFFFFFF, 4'b0000);          // strb = 0: no change
    read_check (12'h010, 32'hAA22CC44);
    write_word (12'h011, 32'h12345678, 4'b1111);          // other address
    read_check (12'h010, 32'hAA22CC44);                   // must be unaffected
    read_check (12'h011, 32'h12345678);

    if (errors == 0) $display("ALL TESTS PASSED");
    else             $display("%0d TEST(S) FAILED", errors);
    $finish;
  end

  // Watchdog: abort if the simulation hangs
  initial begin
    #100000;
    $display("TIMEOUT");
    $finish;
  end
endmodule
