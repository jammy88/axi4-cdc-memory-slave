// Directed test for the AXI4 read path (legal requests only, OKAY responses).
// The SRAM is preloaded with a known pattern; a monitor checks every R beat against
// an independently computed address sequence.
module tb_axi4_slave_rd;
  import axi_pkg::*;

  logic        clk = 0;
  logic        rst_n = 0;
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
  // SRAM read port (DUT side)
  logic        sram_rd_en;
  logic [11:0] sram_rd_addr;
  logic [31:0] sram_rd_data;
  // SRAM write port (testbench side, used only to preload)
  logic        wr_en = 0;
  logic [11:0] wr_addr = '0;
  logic [31:0] wr_data = '0;

  int errors = 0;
  int checks = 0;

  always #5 clk = ~clk;  // 10 ns clock period

  axi4_slave_rd dut (.*);

  sram_1r1w mem (
    .clk(clk), .wr_en(wr_en), .wr_addr(wr_addr), .wr_data(wr_data), .wr_strb(4'hF),
    .rd_en(sram_rd_en), .rd_addr(sram_rd_addr), .rd_data(sram_rd_data)
  );

  task automatic fail(input string msg);
    errors++;
    $display("FAIL @%0t: %s", $time, msg);
  endtask

  // ---------------------------------------------------------------------------
  // Reference model (written independently of burst_addr_gen: plain integer math)
  // ---------------------------------------------------------------------------
  // Known content of word w: unique for every word
  function automatic logic [31:0] mem_word(input logic [11:0] w);
    return {w, ~w, 8'h5A};
  endfunction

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

  function automatic logic [31:0] exp_data(input int start, input int len, input logic [1:0] burst, input int i);
    int byte_addr;
    byte_addr = beat_addr(start, len, burst, i);
    return mem_word(12'(byte_addr >> 2));
  endfunction

  // ---------------------------------------------------------------------------
  // Monitor: runs on every clock edge, independent of the test sequence
  // ---------------------------------------------------------------------------
  logic        busy = 0;            // AR accepted, last R beat not yet accepted
  logic [3:0]  exp_id;
  int          exp_start;
  int          exp_len;
  int          rcnt;
  logic [1:0]  exp_burst;
  logic        prev_rvalid = 0;
  logic        prev_rready = 0;
  logic [3:0]  prev_rid;
  logic [31:0] prev_rdata;
  logic [1:0]  prev_rresp;
  logic        prev_rlast;
  int          rst_edges = 0;
  int          beats_done = 0;
  int          bursts_done = 0;

  always @(posedge clk) begin
    if (!rst_n) begin
      rst_edges++;
      if (rst_edges > 1 && rvalid !== 1'b0)
        fail("rvalid must be 0 during reset");
      busy = 0;
    end else begin
      if ((^{arready, rvalid, sram_rd_en}) === 1'bx)   // reduction XOR is X if any bit is X/Z
        fail("X/Z on arready, rvalid or sram_rd_en");
      if (rvalid && !busy)
        fail("rvalid asserted without an accepted AR");
      if (busy && arready)
        fail("arready asserted while a read is still in flight");
      if (prev_rvalid && !prev_rready) begin
        if (!rvalid)
          fail("rvalid dropped before rready");
        else if ({rid, rdata, rresp, rlast} !== {prev_rid, prev_rdata, prev_rresp, prev_rlast})
          fail("R payload changed while waiting for rready");
      end
      // R handshake: check the beat against the reference
      if (rvalid && rready) begin
        checks++;
        beats_done++;
        if (rid !== exp_id)
          fail($sformatf("RID expected %h got %h", exp_id, rid));
        if (rresp !== RESP_OKAY)
          fail($sformatf("RRESP expected OKAY got %b", rresp));
        if (rdata !== exp_data(exp_start, exp_len, exp_burst, rcnt))
          fail($sformatf("beat %0d RDATA expected %h got %h", rcnt,
                         exp_data(exp_start, exp_len, exp_burst, rcnt), rdata));
        if (rlast !== (rcnt == exp_len))
          fail($sformatf("beat %0d RLAST expected %b got %b", rcnt, (rcnt == exp_len), rlast));
        if (rcnt == exp_len) begin busy = 0; bursts_done++; end
        rcnt++;
      end
      // AR handshake: record what the reference expects
      if (arvalid && arready) begin
        busy = 1; rcnt = 0;
        exp_id = arid; exp_start = araddr; exp_len = arlen; exp_burst = arburst;
      end
    end
    prev_rvalid = rvalid;
    prev_rready = rready;
    prev_rid    = rid;
    prev_rdata  = rdata;
    prev_rresp  = rresp;
    prev_rlast  = rlast;
  end

  // ---------------------------------------------------------------------------
  // Master-side tasks. Inputs change on negedge; the DUT samples on posedge.
  // ---------------------------------------------------------------------------
  int issued_beats = 0;
  int issued_bursts = 0;

  task automatic send_ar(input logic [3:0] id, input logic [15:0] addr,
                         input logic [7:0] len, input logic [1:0] burst);
    @(negedge clk);
    arvalid = 1; arid = id; araddr = addr; arlen = len; arburst = burst; arsize = 3'd2;
    do @(posedge clk); while (!arready);   // handshake happens at this posedge
    issued_bursts++; issued_beats += len + 1;
    @(negedge clk);
    arvalid = 0;
    // Payload is only valid with arvalid: scramble it so a DUT that does not latch it is caught
    arid = 4'hE; araddr = 16'h3C3C; arlen = 8'd1; arburst = 2'b00;
  endtask

  // Accept n beats; wait rdelay cycles with rready low before each beat (0 = ready as soon as valid).
  task automatic recv_r(input int n, input int rdelay);
    for (int i = 0; i < n; i++) begin
      while (rvalid !== 1'b1) @(negedge clk);
      repeat (rdelay) @(negedge clk);
      rready = 1;
      @(posedge clk);                      // R handshake happens here
      @(negedge clk);
      rready = 0;
    end
  endtask

  // Accept n beats with rready held high the whole time (ready before valid).
  task automatic recv_r_hold(input int n);
    int got = 0;
    @(negedge clk);
    rready = 1;
    while (got < n) begin
      @(posedge clk);
      if (rvalid) got++;                   // sampled before the DUT updates
    end
    @(negedge clk);
    rready = 0;
  endtask

  task automatic do_read(input logic [3:0] id, input logic [15:0] addr,
                         input logic [7:0] len, input logic [1:0] burst, input int rdelay);
    send_ar(id, addr, len, burst);
    recv_r(len + 1, rdelay);
  endtask

  // ---------------------------------------------------------------------------
  // Test sequence
  // ---------------------------------------------------------------------------
  initial begin
    $dumpfile("axi4_slave_rd.vcd");
    $dumpvars(0, tb_axi4_slave_rd);

    // Preload every SRAM word with mem_word(w) while the DUT is in reset
    for (int w = 0; w < 4096; w++) begin
      @(negedge clk);
      wr_en = 1; wr_addr = 12'(w); wr_data = mem_word(12'(w));
    end
    @(negedge clk);
    wr_en = 0;
    repeat (2) @(negedge clk);
    rst_n = 1;
    @(negedge clk);
    checks++;
    if (arready !== 1'b1) fail("arready must be 1 in idle after reset");

    // T1: INCR, 4 beats, ready as soon as valid
    do_read(4'h5, 16'h0100, 8'd3, BURST_INCR, 0);
    // T2: single beat
    do_read(4'h6, 16'h0204, 8'd0, BURST_INCR, 0);
    // T3: WRAP, 4 beats starting at 0x34 -> 0x34, 0x38, 0x3C, 0x30
    do_read(4'h8, 16'h0034, 8'd3, BURST_WRAP, 0);
    // T4: FIXED, 4 beats from one address
    do_read(4'h9, 16'h0400, 8'd3, BURST_FIXED, 0);
    // T5: 8 beats, rready delayed 2 cycles before every beat
    do_read(4'hA, 16'h0800, 8'd7, BURST_INCR, 2);
    // T6: two reads back to back, different IDs
    do_read(4'hB, 16'h0900, 8'd1, BURST_INCR, 0);
    do_read(4'hF, 16'h0910, 8'd0, BURST_INCR, 0);
    // T7: last 4 words of the memory
    do_read(4'h0, 16'h3FF0, 8'd3, BURST_INCR, 0);
    // T8: 16-beat INCR
    do_read(4'h3, 16'h0A00, 8'd15, BURST_INCR, 0);
    // T9: 16-beat WRAP starting in the middle of a 64-byte container
    do_read(4'h4, 16'h0C28, 8'd15, BURST_WRAP, 1);
    // T10: rready held high for the whole burst
    send_ar(4'h7, 16'h1000, 8'd7, BURST_INCR);
    recv_r_hold(8);
    // T11: a second AR waits (arvalid held) while the first burst is still returning data
    send_ar(4'h1, 16'h0200, 8'd3, BURST_INCR);
    fork
      recv_r(4, 1);
      send_ar(4'h2, 16'h0300, 8'd1, BURST_WRAP);
    join
    recv_r(2, 0);

    repeat (3) @(negedge clk);
    checks++;
    if (beats_done !== issued_beats || bursts_done !== issued_bursts)
      fail($sformatf("monitor saw %0d beats / %0d bursts, issued %0d / %0d",
                     beats_done, bursts_done, issued_beats, issued_bursts));
    $display("%0d checks, %0d errors", checks, errors);
    if (errors == 0) $display("ALL TESTS PASSED");
    $finish;
  end

  // Watchdog
  initial begin
    #400000;
    $display("TIMEOUT");
    $finish;
  end

endmodule
