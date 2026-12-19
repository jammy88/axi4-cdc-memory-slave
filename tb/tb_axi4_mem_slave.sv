// Self-checking test of the complete AXI4 memory slave (write path, read path, SRAM).
// A reference memory and an independent legality model predict every response:
// directed tests first, then a fixed-seed random mix of legal and illegal requests.
module tb_axi4_mem_slave;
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
  // AR channel
  logic [3:0]  arid = '0;
  logic [15:0] araddr = '0;
  logic [7:0]  arlen = '0;
  logic [2:0]  arsize = 3'd2;
  logic [1:0]  arburst = '0;
  logic        arvalid = 0;
  logic        arready;
  // R channel
  logic [3:0]  rid;
  logic [31:0] rdata;
  logic [1:0]  rresp;
  logic        rlast;
  logic        rvalid;
  logic        rready = 0;

  int errors = 0;
  int checks = 0;

  always #5 clk = ~clk;  // 10 ns clock period

  axi4_mem_slave dut (.*);

  task automatic fail(input string msg);
    errors++;
    $display("FAIL @%0t: %s", $time, msg);
  endtask

  // ---------------------------------------------------------------------------
  // Reference model (plain integer math, independent of the RTL)
  // ---------------------------------------------------------------------------
  logic [31:0] ref_mem [0:4095];   // expected SRAM content, one word per entry

  initial for (int i = 0; i < 4096; i++) ref_mem[i] = '0;

  // Byte address of beat i (4 bytes per beat)
  function automatic int beat_addr(input int start, input int len, input logic [1:0] burst, input int i);
    int container_bytes;
    int container_base;
    case (burst)
      BURST_INCR: return start + 4 * i;
      BURST_WRAP: begin
        container_bytes = (len + 1) * 4;
        container_base  = (start / container_bytes) * container_bytes;
        return container_base + ((start - container_base + 4 * i) % container_bytes);
      end
      default:    return start;         // FIXED
    endcase
  endfunction

  // Is the request legal? (rules of section 4 of the spec)
  function automatic bit is_legal(input int addr, input int len, input int size, input int burst);
    if (size != 2)          return 0;                    // full 4-byte beats only
    if (len > 15)           return 0;                    // at most 16 beats
    if (burst == 3)         return 0;                    // reserved burst type
    if (addr % 4 != 0)      return 0;                    // unaligned start
    if (burst == 2 && !(len == 1 || len == 3 || len == 7 || len == 15)) return 0;   // WRAP length
    for (int i = 0; i <= len; i++)                       // every beat inside the 16 KB SRAM
      if (beat_addr(addr, len, 2'(burst), i) > 16'h3FFF) return 0;
    if (burst == 1 && (addr / 4096) != ((addr + 4 * len) / 4096)) return 0;          // INCR crosses 4 KB
    return 1;
  endfunction

  logic [31:0] beat_data [0:255];   // data of each beat of the next write
  logic [3:0]  beat_strb [0:255];   // WSTRB of each beat of the next write

  // Apply a legal write to the reference memory (only the enabled byte lanes change)
  task automatic ref_write(input int addr, input int len, input logic [1:0] burst);
    int word_addr;
    for (int i = 0; i <= len; i++) begin
      word_addr = beat_addr(addr, len, burst, i) >> 2;
      for (int lane = 0; lane < 4; lane++)
        if (beat_strb[i][lane]) ref_mem[word_addr][8*lane +: 8] = beat_data[i][8*lane +: 8];
    end
  endtask

  // ---------------------------------------------------------------------------
  // Monitor: protocol checks on every clock edge, independent of the test sequence
  // ---------------------------------------------------------------------------
  logic        wr_busy = 0;
  logic        wlast_seen = 0;
  logic        wr_exp_legal = 0;
  logic        rd_busy = 0;
  logic        prev_bvalid = 0;
  logic        prev_bready = 0;
  logic        prev_rvalid = 0;
  logic        prev_rready = 0;
  logic [5:0]  prev_b;            // {bid, bresp}
  logic [38:0] prev_r;            // {rid, rdata, rresp, rlast}
  int          rst_edges = 0;

  always @(posedge clk) begin
    if (!rst_n) begin
      rst_edges++;
      if (rst_edges > 1 && (bvalid !== 1'b0 || rvalid !== 1'b0 || wready !== 1'b0))
        fail("bvalid, rvalid and wready must be 0 during reset");
      wr_busy = 0; rd_busy = 0; wlast_seen = 0;
    end else begin
      if ((^{awready, wready, bvalid, arready, rvalid}) === 1'bx)
        fail("X/Z on a ready/valid output");
      if (wready && !wr_busy)             fail("wready asserted before the AW handshake");
      if (bvalid && !wlast_seen)          fail("bvalid asserted before the WLAST handshake");
      if (wr_busy && awready)             fail("awready asserted while a write is in flight");
      if (rvalid && !rd_busy)             fail("rvalid asserted without an accepted AR");
      if (rd_busy && arready)             fail("arready asserted while a read is in flight");
      if (prev_bvalid && !prev_bready) begin
        if (!bvalid)                      fail("bvalid dropped before bready");
        else if ({bid, bresp} !== prev_b) fail("B payload changed while waiting for bready");
      end
      if (prev_rvalid && !prev_rready) begin
        if (!rvalid)                      fail("rvalid dropped before rready");
        else if ({rid, rdata, rresp, rlast} !== prev_r) fail("R payload changed while waiting for rready");
      end
      // White-box check: the SRAM is written exactly for accepted W beats of legal requests
      if (dut.sram_wr_en !== (wvalid && wready && wr_exp_legal))
        fail("sram_wr_en must be (W handshake && legal request)");
      // Track handshakes
      if (awvalid && awready) begin
        wr_busy = 1; wlast_seen = 0;
        wr_exp_legal = is_legal(awaddr, awlen, awsize, awburst);
      end
      if (wvalid && wready && wlast)      wlast_seen = 1;
      if (bvalid && bready)               begin wr_busy = 0; wlast_seen = 0; end
      if (arvalid && arready)             rd_busy = 1;
      if (rvalid && rready && rlast)      rd_busy = 0;
    end
    prev_bvalid = bvalid;  prev_bready = bready;  prev_b = {bid, bresp};
    prev_rvalid = rvalid;  prev_rready = rready;  prev_r = {rid, rdata, rresp, rlast};
  end

  // ---------------------------------------------------------------------------
  // Master-side tasks. Inputs change on negedge; the DUT samples on posedge.
  // ---------------------------------------------------------------------------
  task automatic send_aw(input logic [3:0] id, input logic [15:0] addr, input logic [7:0] len,
                         input logic [2:0] size, input logic [1:0] burst);
    @(negedge clk);
    awvalid = 1; awid = id; awaddr = addr; awlen = len; awsize = size; awburst = burst;
    do @(posedge clk); while (!awready);   // handshake happens at this posedge
    @(negedge clk);
    awvalid = 0;
    // Payload is only valid with awvalid: scramble it so a DUT that does not latch it is caught
    awid = 4'hE; awaddr = 16'h3C3C; awlen = 8'd1; awsize = 3'd5; awburst = 2'b11;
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

  task automatic recv_b(input logic [3:0] id, input logic [1:0] exp_resp, input int bdelay);
    while (bvalid !== 1'b1) @(negedge clk);
    repeat (bdelay) @(negedge clk);
    bready = 1;
    @(posedge clk);                        // B handshake happens here
    checks++;
    if (bid !== id)         fail($sformatf("BID expected %h got %h", id, bid));
    if (bresp !== exp_resp) fail($sformatf("BRESP expected %b got %b", exp_resp, bresp));
    @(negedge clk);
    bready = 0;
  endtask

  // One complete write: AW, len + 1 W beats (always all of them, legal or not), then B.
  task automatic write_txn(input logic [3:0] id, input logic [15:0] addr, input logic [7:0] len,
                           input logic [2:0] size, input logic [1:0] burst,
                           input int wgap, input int bdelay);
    bit legal;
    legal = is_legal(addr, len, size, burst);
    send_aw(id, addr, len, size, burst);
    send_w(len + 1, wgap);
    recv_b(id, legal ? RESP_OKAY : RESP_SLVERR, bdelay);
    if (legal) ref_write(addr, len, burst);
  endtask

  // One complete read: AR, then len + 1 R beats, each checked against the reference memory.
  task automatic read_txn(input logic [3:0] id, input logic [15:0] addr, input logic [7:0] len,
                          input logic [2:0] size, input logic [1:0] burst, input int rdelay);
    bit          legal;
    logic [31:0] exp_data;
    legal = is_legal(addr, len, size, burst);
    send_ar(id, addr, len, size, burst);
    for (int i = 0; i <= len; i++) begin
      while (rvalid !== 1'b1) @(negedge clk);
      repeat (rdelay) @(negedge clk);
      rready = 1;
      @(posedge clk);                      // R handshake happens here
      exp_data = legal ? ref_mem[beat_addr(addr, len, burst, i) >> 2] : 32'd0;
      checks++;
      if (rid !== id)                fail($sformatf("RID expected %h got %h", id, rid));
      if (rresp !== (legal ? RESP_OKAY : RESP_SLVERR))
                                     fail($sformatf("beat %0d RRESP expected %b got %b", i,
                                                    legal ? RESP_OKAY : RESP_SLVERR, rresp));
      if (rdata !== exp_data)        fail($sformatf("beat %0d RDATA expected %h got %h (addr %h)", i, exp_data, rdata, addr));
      if (rlast !== (i == len))      fail($sformatf("beat %0d RLAST expected %b got %b", i, (i == len), rlast));
      @(negedge clk);
      rready = 0;
    end
  endtask

  task automatic send_ar(input logic [3:0] id, input logic [15:0] addr, input logic [7:0] len,
                         input logic [2:0] size, input logic [1:0] burst);
    @(negedge clk);
    arvalid = 1; arid = id; araddr = addr; arlen = len; arsize = size; arburst = burst;
    do @(posedge clk); while (!arready);
    @(negedge clk);
    arvalid = 0;
    arid = 4'hE; araddr = 16'h3C3C; arlen = 8'd1; arsize = 3'd5; arburst = 2'b11;
  endtask

  // Shorthands: legal-size requests, no delays
  task automatic wr(input logic [3:0] id, input logic [15:0] addr, input logic [7:0] len, input logic [1:0] burst);
    write_txn(id, addr, len, 3'd2, burst, 0, 0);
  endtask
  task automatic rd(input logic [3:0] id, input logic [15:0] addr, input logic [7:0] len, input logic [1:0] burst);
    read_txn(id, addr, len, 3'd2, burst, 0);
  endtask

  // beat i = base + i, same WSTRB on every beat
  task automatic fill_beats(input int n, input logic [31:0] base, input logic [3:0] strb);
    for (int i = 0; i < n; i++) begin
      beat_data[i] = base + i;
      beat_strb[i] = strb;
    end
  endtask

  task automatic fill_random(input int n);
    for (int i = 0; i < n; i++) begin
      beat_data[i] = $urandom;
      beat_strb[i] = 4'($urandom);
    end
  endtask

  // Illegal write then illegal read of the same request; memory must stay untouched
  task automatic illegal_pair(input logic [3:0] id, input logic [15:0] addr, input logic [7:0] len,
                              input logic [2:0] size, input logic [1:0] burst);
    fill_beats(len + 1, 32'hBAD0_0000, 4'b1111);
    write_txn(id, addr, len, size, burst, 0, 0);
    read_txn(id, addr, len, size, burst, 0);
  endtask

  // One random request: mostly legal, with every kind of error possible
  task automatic random_txn();
    logic [3:0]  id;
    logic [15:0] addr;
    logic [7:0]  len;
    logic [2:0]  size;
    logic [1:0]  burst;
    int dice;
    id    = 4'($urandom);
    size  = ($urandom_range(9, 0) == 0) ? 3'($urandom) : 3'd2;
    burst = ($urandom_range(19, 0) == 0) ? 2'b11 : 2'($urandom_range(2, 0));
    dice = $urandom_range(9, 0);
    if (dice < 8)       len = 8'($urandom_range(15, 0));
    else if (dice == 8) len = 8'($urandom_range(40, 16));
    else             len = 8'($urandom_range(100, 0));
    if (burst == BURST_WRAP && $urandom_range(9, 0) < 7) begin
      case ($urandom_range(3, 0))
        0: len = 8'd1;
        1: len = 8'd3;
        2: len = 8'd7;
        default: len = 8'd15;
      endcase
    end
    dice = $urandom_range(9, 0);
    if (dice < 3)       addr = 16'($urandom_range(32'h0400, 0));                              // small window: reads hit written data
    else if (dice < 6)  addr = 16'($urandom_range(32'h4100, 0));                              // anywhere, a bit past the end
    else if (dice < 9)  addr = 16'($urandom_range(5, 1) * 4096 - 4 * $urandom_range(20, 0));  // near a 4 KB boundary
    else             addr = 16'(16'h4000 - 4 * $urandom_range(20, 0));                     // near the end of the SRAM
    if ($urandom_range(9, 0) != 0) addr[1:0] = 2'b00;                                      // 90 % aligned
    if ($urandom_range(1, 0)) begin
      fill_random(len + 1);
      write_txn(id, addr, len, size, burst, $urandom_range(2, 0), $urandom_range(2, 0));
    end else begin
      read_txn(id, addr, len, size, burst, $urandom_range(2, 0));
    end
  endtask

  // ---------------------------------------------------------------------------
  // Test sequence
  // ---------------------------------------------------------------------------
  initial begin
    $dumpfile("axi4_mem_slave.vcd");
    $dumpvars(0, tb_axi4_mem_slave);

    repeat (4) @(negedge clk);
    rst_n = 1;
    @(negedge clk);
    checks += 2;
    if (awready !== 1'b1) fail("awready must be 1 in idle after reset");
    if (arready !== 1'b1) fail("arready must be 1 in idle after reset");

    // ---- Legal transactions: write, then read back with the same and with other burst types
    // T1: INCR, 4 beats
    fill_beats(4, 32'h1111_0000, 4'b1111);
    wr(4'h1, 16'h0100, 8'd3, BURST_INCR);
    rd(4'h1, 16'h0100, 8'd3, BURST_INCR);
    // T2: partial strobes merge into existing words
    fill_beats(2, 32'hAABB_CCDD, 4'b0101);
    wr(4'h2, 16'h0100, 8'd1, BURST_INCR);
    rd(4'h2, 16'h0100, 8'd3, BURST_INCR);
    // T3: WRAP, 4 beats from 0x34: written in wrap order, read back with INCR (words 0x30..0x3C) and WRAP
    fill_beats(4, 32'hB000_0000, 4'b1111);
    wr(4'h3, 16'h0034, 8'd3, BURST_WRAP);
    rd(4'h3, 16'h0030, 8'd3, BURST_INCR);
    rd(4'h3, 16'h0034, 8'd3, BURST_WRAP);
    // T4: FIXED: last beat wins
    fill_beats(4, 32'hC000_0000, 4'b1111);
    wr(4'h4, 16'h0400, 8'd3, BURST_FIXED);
    rd(4'h4, 16'h0400, 8'd3, BURST_FIXED);
    rd(4'h4, 16'h0400, 8'd1, BURST_INCR);
    // T5: 16 beats, INCR and WRAP from the middle of a 64-byte container
    fill_beats(16, 32'h1000_0000, 4'b1111);
    wr(4'h5, 16'h0A00, 8'd15, BURST_INCR);
    rd(4'h5, 16'h0A00, 8'd15, BURST_INCR);
    fill_beats(16, 32'h2000_0000, 4'b1111);
    wr(4'h6, 16'h0C28, 8'd15, BURST_WRAP);
    rd(4'h6, 16'h0C28, 8'd15, BURST_WRAP);
    rd(4'h6, 16'h0C00, 8'd15, BURST_INCR);
    // T6: slow master (W gaps, delayed B, delayed R)
    fill_beats(8, 32'hD000_0000, 4'b1111);
    write_txn(4'h7, 16'h0800, 8'd7, 3'd2, BURST_INCR, 2, 3);
    read_txn(4'h7, 16'h0800, 8'd7, 3'd2, BURST_INCR, 2);
    // T7: legal edges: INCR ending at the 4 KB boundary, INCR starting at one, first and last words
    fill_beats(4, 32'hE000_0000, 4'b1111);
    wr(4'h8, 16'h0FF0, 8'd3, BURST_INCR);                 // 0xFF0..0xFFC: ends exactly at the boundary
    rd(4'h8, 16'h0FF0, 8'd3, BURST_INCR);
    wr(4'h9, 16'h1000, 8'd3, BURST_INCR);                 // starts exactly at the next block
    rd(4'h9, 16'h1000, 8'd3, BURST_INCR);
    wr(4'hA, 16'h3FF0, 8'd3, BURST_INCR);                 // last 4 words of the SRAM
    rd(4'hA, 16'h3FF0, 8'd3, BURST_INCR);
    fill_beats(1, 32'hF000_0000, 4'b1111);
    wr(4'hB, 16'h3FFC, 8'd0, BURST_INCR);                 // very last word
    rd(4'hB, 16'h3FFC, 8'd0, BURST_INCR);
    wr(4'hC, 16'h0000, 8'd0, BURST_INCR);                 // very first word
    rd(4'hC, 16'h0000, 8'd0, BURST_INCR);
    // T8: write and read at the same time, different addresses
    fill_beats(8, 32'h5000_0000, 4'b1111);
    fork
      wr(4'h1, 16'h1800, 8'd7, BURST_INCR);
      rd(4'h2, 16'h0A00, 8'd15, BURST_INCR);
    join

    // ---- Illegal transactions: SLVERR, all beats consumed, memory unchanged
    fill_beats(16, 32'h0A0A_0000, 4'b1111);
    wr(4'h1, 16'h0300, 8'd15, BURST_INCR);               // known data to protect
    illegal_pair(4'h1, 16'h0300, 8'd3, 3'd1, BURST_INCR);     // AxSIZE = 2 bytes
    illegal_pair(4'h2, 16'h0300, 8'd3, 3'd3, BURST_INCR);     // AxSIZE = 8 bytes
    illegal_pair(4'h3, 16'h0300, 8'd16, 3'd2, BURST_INCR);    // 17 beats
    illegal_pair(4'h4, 16'h0300, 8'd255, 3'd2, BURST_INCR);   // 256 beats
    illegal_pair(4'h5, 16'h0300, 8'd3, 3'd2, 2'b11);          // reserved burst type
    illegal_pair(4'h6, 16'h0302, 8'd3, 3'd2, BURST_INCR);     // unaligned start
    illegal_pair(4'h7, 16'h0300, 8'd2, 3'd2, BURST_WRAP);     // WRAP with 3 beats
    illegal_pair(4'h8, 16'h0300, 8'd4, 3'd2, BURST_WRAP);     // WRAP with 5 beats
    illegal_pair(4'h9, 16'h0300, 8'd0, 3'd2, BURST_WRAP);     // WRAP with 1 beat
    illegal_pair(4'hA, 16'h0FF8, 8'd3, 3'd2, BURST_INCR);     // crosses the 4 KB boundary at 0x1000
    illegal_pair(4'hB, 16'h0FFC, 8'd1, 3'd2, BURST_INCR);     // crosses by one beat
    illegal_pair(4'hC, 16'h2FF0, 8'd7, 3'd2, BURST_INCR);     // crosses the boundary at 0x3000
    illegal_pair(4'hD, 16'h4000, 8'd0, 3'd2, BURST_INCR);     // first address past the SRAM
    illegal_pair(4'hE, 16'h3FFC, 8'd1, 3'd2, BURST_INCR);     // second beat leaves the SRAM
    illegal_pair(4'hF, 16'h4000, 8'd3, 3'd2, BURST_FIXED);    // FIXED outside the SRAM
    illegal_pair(4'h1, 16'h4010, 8'd3, 3'd2, BURST_WRAP);     // WRAP outside the SRAM
    illegal_pair(4'h2, 16'hFFFC, 8'd3, 3'd2, BURST_INCR);     // address sum overflows 16 bits
    // Protected data and the words an unchecked 12-bit address would alias onto must be intact
    rd(4'h1, 16'h0300, 8'd15, BURST_INCR);
    rd(4'h2, 16'h0000, 8'd3, BURST_INCR);
    rd(4'h3, 16'h3FF0, 8'd3, BURST_INCR);
    rd(4'h4, 16'h0FF0, 8'd3, BURST_INCR);
    rd(4'h5, 16'h1000, 8'd3, BURST_INCR);

    // ---- Random mix of legal and illegal requests
    for (int n = 0; n < 300; n++) random_txn();

    repeat (3) @(negedge clk);
    $display("%0d checks, %0d errors", checks, errors);
    if (errors == 0) $display("ALL TESTS PASSED");
    $finish;
  end

  // Watchdog
  initial begin
    #20000000;
    $display("TIMEOUT");
    $finish;
  end

endmodule
