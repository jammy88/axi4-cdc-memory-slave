module tb_burst_addr_gen;
  import axi_pkg::*;
  logic [15:0] addr;
  logic [3:0]  len;
  logic [1:0]  burst;
  logic [15:0] next_addr;
  int          errors = 0;
  int          checks = 0;
  burst_addr_gen dut (.*);
  task automatic check_next(input logic [15:0] a, input logic [3:0] l,
                            input logic [1:0] b, input logic [15:0] expected);
    addr = a; len = l; burst = b;
    #1;
    checks++;
    if (next_addr !== expected) begin
      errors++;
      $display("FAIL: burst=%b len=%0d addr=%h expected=%h got=%h", b, l, a, expected, next_addr);
    end
  endtask
  
  initial begin
    check_next(16'h0100, 4'd3,  BURST_FIXED, 16'h0100);
    check_next(16'h3FFC, 4'd15, BURST_FIXED, 16'h3FFC);
    check_next(16'h0200, 4'd3, BURST_INCR, 16'h0204);
    check_next(16'h0204, 4'd3, BURST_INCR, 16'h0208);
    check_next(16'h0208, 4'd3, BURST_INCR, 16'h020C);
    check_next(16'h00FC, 4'd7, BURST_INCR, 16'h0100);
    check_next(16'h001C, 4'd3, BURST_WRAP, 16'h0010);
    check_next(16'h0010, 4'd3, BURST_WRAP, 16'h0014);
    check_next(16'h0014, 4'd3, BURST_WRAP, 16'h0018);
    check_next(16'h0018, 4'd3, BURST_WRAP, 16'h001C);
    check_next(16'h0034, 4'd3, BURST_WRAP, 16'h0038);
    check_next(16'h0038, 4'd3, BURST_WRAP, 16'h003C);
    check_next(16'h003C, 4'd3, BURST_WRAP, 16'h0030);
    check_next(16'h002C, 4'd7, BURST_WRAP, 16'h0030);
    check_next(16'h0030, 4'd7, BURST_WRAP, 16'h0034);
    check_next(16'h0034, 4'd7, BURST_WRAP, 16'h0038);
    check_next(16'h0038, 4'd7, BURST_WRAP, 16'h003C);
    check_next(16'h003C, 4'd7, BURST_WRAP, 16'h0020);
    check_next(16'h0020, 4'd7, BURST_WRAP, 16'h0024);
    check_next(16'h0024, 4'd7, BURST_WRAP, 16'h0028);
    check_next(16'h0004, 4'd1, BURST_WRAP, 16'h0000);
    check_next(16'h0000, 4'd1, BURST_WRAP, 16'h0004);
    check_next(16'h000C, 4'd1, BURST_WRAP, 16'h0008);
    check_next(16'h003C, 4'd15, BURST_WRAP, 16'h0000);
    check_next(16'h007C, 4'd15, BURST_WRAP, 16'h0040);
    check_next(16'h0040, 4'd15, BURST_WRAP, 16'h0044);
    check_next(16'h3FFC, 4'd3, BURST_WRAP, 16'h3FF0);
    check_next(16'h3FF0, 4'd3, BURST_WRAP, 16'h3FF4);
    check_next(16'h0040, 4'd3, 2'b11, 16'h0040);
    $display("%0d checks, %0d errors", checks, errors);
    if (errors == 0) $display("ALL TESTS PASSED");
    $finish;
  end
endmodule
