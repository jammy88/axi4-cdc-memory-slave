// Directed test for the AXI4 write path (legal transactions only, OKAY responses).
// The DUT is connected to a real sram_1r1w; results are checked by reading the SRAM.
module tb_axi4_slave_wr;
  import axi_pkg::*;

  logic        clk = 0;
  logic        rst_n = 0;
  // AW channel
  logic [3:0]  awid = '0;
  logic [15:0] awaddr = '0;
  logic [7:0]  awlen = '0;
  logic [2:0]  awsize = 3'd2;
  logic [1:0]  awburst = '0;
  logic        awvalid = 0;
  logic        awready;
  // W channel
  logic [31:0] wdata = '0;
  logic [3:0]  wstrb = '0;
  logic        wlast = 0;
  logic        wvalid = 0;
  logic        wready;
  // B channel
  logic [3:0]  bid;
  logic [1:0]  bresp;
  logic        bvalid;
  logic        bready = 0;
  // SRAM write port (DUT -> SRAM) and a read port used only by this testbench
  logic        sram_wr_en;
  logic [11:0] sram_wr_addr;
  logic [31:0] sram_wr_data;
  logic [3:0]  sram_wr_strb;
  logic        rd_en = 0;
  logic [11:0] rd_addr = '0;
  logic [31:0] rd_data;

  int errors = 0;
  int checks = 0;

  always #5 clk = ~clk;  // 10 ns clock period

  axi4_slave_wr dut (.*);

  sram_1r1w mem (
    .clk(clk), .wr_en(sram_wr_en), .wr_addr(sram_wr_addr),
    .wr_data(sram_wr_data), .wr_strb(sram_wr_strb),
    .rd_en(rd_en), .rd_addr(rd_addr), .rd_data(rd_data)
  );

  task automatic fail(input string msg);
    errors++;
    $display("FAIL @%0t: %s", $time, msg);
  endtask

  // ---------------------------------------------------------------------------
  // Protocol checker: runs on every clock edge, independent of the test sequence
  // ---------------------------------------------------------------------------
  logic        aw_seen = 0;       // AW accepted, WLAST not yet accepted
  logic        wlast_seen = 0;    // WLAST accepted, B not yet accepted
  logic        busy = 0;          // a write is in flight (AW accepted, B not yet accepted)
  logic        prev_bvalid = 0;
  logic        prev_bready = 0;
  logic [3:0]  prev_bid;
  logic [1:0]  prev_bresp;
  int          rst_edges = 0;

  always @(posedge clk) begin
    if (!rst_n) begin
      rst_edges++;
      if (rst_edges > 1 && (bvalid !== 1'b0 || wready !== 1'b0))
        fail("bvalid and wready must be 0 during reset");
      aw_seen <= 0; wlast_seen <= 0; busy <= 0;
    end else begin
      if ((^{awready, wready, bvalid}) === 1'bx)   // reduction XOR is X if any bit is X/Z
        fail("X/Z on awready, wready or bvalid");
      if (wready && !aw_seen)
        fail("wready asserted before the AW handshake");
      if (bvalid && !wlast_seen)
        fail("bvalid asserted before the WLAST handshake");
      if (busy && awready)
        fail("awready asserted while a write is still in flight");
      if (prev_bvalid && !prev_bready) begin
        if (!bvalid)
          fail("bvalid dropped before bready");
        else if (bid !== prev_bid || bresp !== prev_bresp)
          fail("B payload changed while waiting for bready");
      end
      // One SRAM write per accepted W beat, and no other SRAM writes
      if (sram_wr_en !== (wvalid && wready))
        fail("sram_wr_en must equal the W handshake (wvalid && wready)");
      // Track handshakes
      if (awvalid && awready)         begin aw_seen <= 1; busy <= 1; end
      if (wvalid && wready && wlast)  begin wlast_seen <= 1; aw_seen <= 0; end
      if (bvalid && bready)           begin wlast_seen <= 0; busy <= 0; end
    end
    prev_bvalid <= bvalid;
    prev_bready <= bready;
    prev_bid    <= bid;
    prev_bresp  <= bresp;
  end

  // ---------------------------------------------------------------------------
  // Master-side tasks. Inputs change on negedge; the DUT samples on posedge.
  // ---------------------------------------------------------------------------
  logic [31:0] beat_data [0:15];   // data of each beat of the next write
  logic [3:0]  beat_strb [0:15];   // WSTRB of each beat of the next write

  // Fill n beats with base + beat index and one WSTRB value
  task automatic fill_beats(input int n, input logic [31:0] base, input logic [3:0] strb);
    for (int i = 0; i < n; i++) begin
      beat_data[i] = base + i;
      beat_strb[i] = strb;
    end
  endtask

  task automatic send_aw(input logic [3:0] id, input logic [15:0] addr,
                         input logic [7:0] len, input logic [1:0] burst);
    @(negedge clk);
    awvalid = 1; awid = id; awaddr = addr; awlen = len; awburst = burst; awsize = 3'd2;
    do @(posedge clk); while (!awready);   // handshake happens at this posedge
    @(negedge clk);
    awvalid = 0;
    // Payload is only valid with awvalid: scramble it so a DUT that does not latch it is caught
    awid = 4'hE; awaddr = 16'h3C3C; awlen = 8'd1; awburst = 2'b00;
  endtask

  // Send n beats. wgap = idle cycles between beats (0 = back-to-back).
  task automatic send_w(input int n, input int wgap);
    @(negedge clk);
    for (int i = 0; i < n; i++) begin
      wvalid = 1; wdata = beat_data[i]; wstrb = beat_strb[i]; wlast = (i == n - 1);
      do @(posedge clk); while (!wready);
      @(negedge clk);
      if (wgap > 0 && i != n - 1) begin
        wvalid = 0; wlast = 0; wdata = 32'hDEAD_BEEF; wstrb = 4'b1111;
        repeat (wgap) @(negedge clk);
      end
    end
    wvalid = 0; wlast = 0; wdata = 32'hDEAD_BEEF; wstrb = 4'b1111;
  endtask

  // Wait for bvalid, delay bready by bdelay cycles, then accept and check the response.
  task automatic recv_b(input logic [3:0] id, input int bdelay);
    while (bvalid !== 1'b1) @(negedge clk);
    repeat (bdelay) @(negedge clk);
    bready = 1;
    @(posedge clk);                        // B handshake happens here
    checks++;
    if (bvalid !== 1'b1) fail("bvalid not held until bready");
    if (bid !== id)      fail($sformatf("BID expected %h got %h", id, bid));
    if (bresp !== RESP_OKAY) fail($sformatf("BRESP expected OKAY got %b", bresp));
    @(negedge clk);
    bready = 0;
  endtask

  task automatic do_write(input logic [3:0] id, input logic [15:0] addr,
                          input logic [7:0] len, input logic [1:0] burst,
                          input int wgap, input int bdelay);
    send_aw(id, addr, len, burst);
    send_w(len + 1, wgap);
    recv_b(id, bdelay);
  endtask

  // Read one SRAM word (sync read, 1-cycle latency) and compare.
  task automatic check_word(input logic [11:0] word, input logic [31:0] expected);
    @(negedge clk);
    rd_en = 1; rd_addr = word;
    @(negedge clk);
    rd_en = 0;
    checks++;
    if (rd_data !== expected)
      fail($sformatf("mem[%h] expected %h got %h", word, expected, rd_data));
  endtask

  // ---------------------------------------------------------------------------
  // Test sequence
  // ---------------------------------------------------------------------------
  initial begin
    $dumpfile("axi4_slave_wr.vcd");
    $dumpvars(0, tb_axi4_slave_wr);

    repeat (4) @(negedge clk);
    rst_n = 1;
    @(negedge clk);
    checks++;
    if (awready !== 1'b1) fail("awready must be 1 in idle after reset");

    // T1: INCR, 4 beats, full strobes. Byte addr 0x100 = word 0x40.
    fill_beats(4, 32'h1111_1111, 4'b1111);
    beat_data[1] = 32'h2222_2222; beat_data[2] = 32'h3333_3333; beat_data[3] = 32'h4444_4444;
    do_write(4'h5, 16'h0100, 8'd3, BURST_INCR, 0, 0);
    check_word(12'h040, 32'h1111_1111);
    check_word(12'h041, 32'h2222_2222);
    check_word(12'h042, 32'h3333_3333);
    check_word(12'h043, 32'h4444_4444);
    check_word(12'h044, 32'h0000_0000);   // beyond the burst: untouched

    // T2: partial strobes. Byte addr 0x200 = word 0x80.
    beat_data[0] = 32'hAABB_CCDD; beat_strb[0] = 4'b1111;
    beat_data[1] = 32'h1122_3344; beat_strb[1] = 4'b0101;   // lanes 0 and 2 only
    do_write(4'h6, 16'h0200, 8'd1, BURST_INCR, 0, 0);
    check_word(12'h080, 32'hAABB_CCDD);
    check_word(12'h081, 32'h0022_0044);

    // T3: single beat, strobes 1010 merge into the existing word 0x81
    beat_data[0] = 32'hFF00_FF00; beat_strb[0] = 4'b1010;
    do_write(4'h7, 16'h0204, 8'd0, BURST_INCR, 0, 0);
    check_word(12'h081, 32'hFF22_FF44);

    // T4: WRAP, 4 beats starting at 0x34 -> addresses 0x34, 0x38, 0x3C, 0x30
    fill_beats(4, 32'hB000_0000, 4'b1111);
    do_write(4'h8, 16'h0034, 8'd3, BURST_WRAP, 0, 0);
    check_word(12'h00D, 32'hB000_0000);
    check_word(12'h00E, 32'hB000_0001);
    check_word(12'h00F, 32'hB000_0002);
    check_word(12'h00C, 32'hB000_0003);

    // T5: FIXED, 4 beats to one address: the last beat wins. Byte addr 0x400 = word 0x100.
    fill_beats(4, 32'hC000_0000, 4'b1111);
    do_write(4'h9, 16'h0400, 8'd3, BURST_FIXED, 0, 0);
    check_word(12'h100, 32'hC000_0003);
    check_word(12'h101, 32'h0000_0000);

    // T6: 8 beats, 2 idle cycles between W beats, B delayed 3 cycles. Byte addr 0x800 = word 0x200.
    fill_beats(8, 32'hD000_0000, 4'b1111);
    do_write(4'hA, 16'h0800, 8'd7, BURST_INCR, 2, 3);
    for (int i = 0; i < 8; i++) check_word(12'h200 + i, 32'hD000_0000 + i);

    // T7: two writes back to back, different IDs
    fill_beats(2, 32'hE100_0000, 4'b1111);
    do_write(4'hB, 16'h0900, 8'd1, BURST_INCR, 0, 0);
    beat_data[0] = 32'hE200_0000; beat_strb[0] = 4'b1111;
    do_write(4'hF, 16'h0910, 8'd0, BURST_INCR, 0, 0);
    check_word(12'h240, 32'hE100_0000);
    check_word(12'h241, 32'hE100_0001);
    check_word(12'h244, 32'hE200_0000);

    // T8: last 4 words of the memory (byte addr 0x3FF0 = word 0xFFC)
    fill_beats(4, 32'hF000_0000, 4'b1111);
    do_write(4'h0, 16'h3FF0, 8'd3, BURST_INCR, 0, 0);
    for (int i = 0; i < 4; i++) check_word(12'hFFC + i, 32'hF000_0000 + i);

    // T9: 16-beat INCR. Byte addr 0xA00 = word 0x280.
    fill_beats(16, 32'h1000_0000, 4'b1111);
    do_write(4'h3, 16'h0A00, 8'd15, BURST_INCR, 0, 0);
    for (int i = 0; i < 16; i++) check_word(12'h280 + i, 32'h1000_0000 + i);

    // T10: 16-beat WRAP starting at word 10 of the 64-byte container at 0xC00 (word 0x300)
    fill_beats(16, 32'h2000_0000, 4'b1111);
    do_write(4'h4, 16'h0C28, 8'd15, BURST_WRAP, 0, 0);
    for (int i = 0; i < 16; i++) check_word(12'h300 + ((10 + i) % 16), 32'h2000_0000 + i);

    repeat (3) @(negedge clk);
    $display("%0d checks, %0d errors", checks, errors);
    if (errors == 0) $display("ALL TESTS PASSED");
    $finish;
  end

  // Watchdog
  initial begin
    #200000;
    $display("TIMEOUT");
    $finish;
  end
endmodule
