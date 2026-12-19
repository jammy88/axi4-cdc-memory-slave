// Testbench top: clocks, reset, DUT, interface and the directed tests.
// The DUT is the CDC version: AXI side on clk (10 ns), slave and SRAM on mem_clk.
// The mem_clk period comes from +MEM_PERIOD=<ns> (default 10.0), so a regression can sweep ratios.
// The scoreboard checks every transaction the monitor sees; each test also checks its own expected data.
module tb_top;
  import axi_pkg::*;
  import axi_tb_pkg::*;

  localparam int CLK_HALF_PERIOD = 5;        // 10 time units per cycle
  localparam int WATCHDOG_TIME   = 50000000;  // 50 ms: slow mem_clk runs take longer
  localparam int N_RANDOM        = 1000;      // random transactions, one at a time
  localparam int N_PAIRS         = 100;      // random write + read pairs run at the same time

  logic clk   = 1'b0;
  logic rst_n = 1'b0;

  always #CLK_HALF_PERIOD clk = ~clk;

  // Memory-side clock: period from the command line, started with a phase offset
  // so its edges do not line up with clk
  logic mem_clk    = 1'b0;
  real  mem_period = 10.0;

  initial begin
    if (!$value$plusargs("MEM_PERIOD=%f", mem_period)) mem_period = 10.0;
    #1.3;
    forever #(mem_period / 2.0) mem_clk = ~mem_clk;
  end

  axi_if axi (.clk(clk), .rst_n(rst_n));

  axi4_mem_slave_cdc dut (
    .clk     (clk),
    .mem_clk (mem_clk),
    .rst_n   (rst_n),
    .awid    (axi.awid),    .awaddr (axi.awaddr),  .awlen   (axi.awlen),
    .awsize  (axi.awsize),  .awburst(axi.awburst), .awvalid (axi.awvalid), .awready(axi.awready),
    .wdata   (axi.wdata),   .wstrb  (axi.wstrb),   .wlast   (axi.wlast),
    .wvalid  (axi.wvalid),  .wready (axi.wready),
    .bid     (axi.bid),     .bresp  (axi.bresp),   .bvalid  (axi.bvalid), .bready (axi.bready),
    .arid    (axi.arid),    .araddr (axi.araddr),  .arlen   (axi.arlen),
    .arsize  (axi.arsize),  .arburst(axi.arburst), .arvalid (axi.arvalid), .arready(axi.arready),
    .rid     (axi.rid),     .rdata  (axi.rdata),   .rresp   (axi.rresp),
    .rlast   (axi.rlast),   .rvalid (axi.rvalid),  .rready  (axi.rready)
  );

  // ---------------------------------------------------------------------------
  // Environment and checking helpers
  // ---------------------------------------------------------------------------
  axi_master_bfm      bfm;
  axi_monitor         mon;
  scoreboard          sb;
  axi_cov             cov;
  mailbox #(axi_txn)  mon2sb;

  int checks = 0;
  int errors = 0;

  task automatic check(bit cond, string msg);
    checks++;
    if (!cond) begin
      errors++;
      $display("FAIL @%0t: %s", $time, msg);
    end
  endtask

  task automatic do_write(axi_txn t);
    bfm.write(t);
    cov.sample_timing(t);
  endtask

  task automatic do_read(axi_txn t);
    bfm.read(t);
    cov.sample_timing(t);
  endtask

  // One request that is illegal in exactly one way; the slave must answer SLVERR
  task automatic illegal_request(bit is_write, err_kind_e kind);
    axi_txn      t = new();
    logic [15:0] a  = 16'h0100;
    logic [7:0]  l  = 8'd1;
    logic [1:0]  b  = BURST_INCR;
    logic [2:0]  sz = 3'd2;
    case (kind)
      ERR_SIZE:     sz = 3'd1;
      ERR_LEN:      l  = 8'd16;
      ERR_BURST:    b  = 2'b11;
      ERR_ALIGN:    a  = 16'h0102;
      ERR_WRAP_LEN: begin b = BURST_WRAP; l = 8'd2; end
      ERR_4KB:      begin a = 16'h0FF8; l = 8'd3; end
      ERR_RANGE:    a  = 16'h4000;
      default: ;
    endcase
    t.setup(is_write, 4'h7, a, l, b);
    t.size = sz;
    t.fill_data(32'hBAD0_0000, 4'b1111);
    if (is_write) do_write(t);
    else          do_read(t);
    check(t.resp === RESP_SLVERR,
          $sformatf("T10: %s %s must give SLVERR", is_write ? "write" : "read", kind.name()));
  endtask

  // Read len + 1 beats and compare them with the expected data
  task automatic read_expect(logic [3:0] id, logic [15:0] addr, logic [7:0] len,
                             logic [1:0] burst, logic [31:0] exp[]);
    axi_txn t = new();
    t.setup(0, id, addr, len, burst);
    do_read(t);
    check(t.resp === RESP_OKAY, $sformatf("read %h: expected OKAY, got %b", addr, t.resp));
    check(t.data.size() == exp.size(), "read beat count");
    foreach (exp[i])
      check(t.data[i] === exp[i],
            $sformatf("read %h beat %0d: expected %h got %h", addr, i, exp[i], t.data[i]));
  endtask

  // Total assertion failures: protocol checks on both sides of the bridge plus the five FIFOs
  function automatic int unsigned sva_failures();
    return dut.u_core.u_sva.n_fail + dut.u_sva_outer.n_fail
         + dut.u_aw_fifo.u_fifo_sva.n_fail + dut.u_w_fifo.u_fifo_sva.n_fail
         + dut.u_ar_fifo.u_fifo_sva.n_fail + dut.u_b_fifo.u_fifo_sva.n_fail
         + dut.u_r_fifo.u_fifo_sva.n_fail;
  endfunction

  // ---------------------------------------------------------------------------
  // Performance probe for T11, measured passively on both sides of the bridge.
  // perf_phase: 0 = off, 1 = write being measured, 2 = read being measured.
  // Times are cycle numbers; -1 means "not seen yet".
  // ---------------------------------------------------------------------------
  int perf_phase = 0;
  int clk_cycle  = 0;
  int mem_cycle = 0;
  // clk side
  int p_aw;
  int p_w_first;
  int p_w_last;
  int p_w_beats;
  int p_bvalid;
  int p_ar;
  int p_rvalid;
  int p_r_first;
  int p_r_last;
  int p_r_beats;
  // mem_clk side (inside the bridge, at the slave's own ports)
  int m_ar;
  int m_rvalid;
  int m_r_first;
  int m_r_last;
  int m_r_beats;

  task automatic perf_clear();
    p_aw = -1; p_w_first = -1; p_w_last = -1; p_w_beats = 0; p_bvalid = -1;
    p_ar = -1; p_rvalid  = -1; p_r_first = -1; p_r_last = -1; p_r_beats = 0;
    m_ar = -1; m_rvalid  = -1; m_r_first = -1; m_r_last = -1; m_r_beats = 0;
  endtask

  always @(posedge clk) begin
    if (perf_phase == 1) begin
      if (axi.awvalid && axi.awready) p_aw = clk_cycle;
      if (axi.wvalid && axi.wready) begin
        if (p_w_first < 0) p_w_first = clk_cycle;
        p_w_last = clk_cycle;
        p_w_beats++;
      end
      if (axi.bvalid && p_bvalid < 0) p_bvalid = clk_cycle;
    end
    if (perf_phase == 2) begin
      if (axi.arvalid && axi.arready) p_ar = clk_cycle;
      if (axi.rvalid && p_rvalid < 0) p_rvalid = clk_cycle;
      if (axi.rvalid && axi.rready) begin
        if (p_r_first < 0) p_r_first = clk_cycle;
        p_r_last = clk_cycle;
        p_r_beats++;
      end
    end
    clk_cycle++;
  end

  always @(posedge mem_clk) begin
    if (perf_phase == 2) begin
      if (dut.mem_arvalid && dut.mem_arready) m_ar = mem_cycle;
      if (dut.mem_rvalid && m_rvalid < 0) m_rvalid = mem_cycle;
      if (dut.mem_rvalid && dut.mem_rready) begin
        if (m_r_first < 0) m_r_first = mem_cycle;
        m_r_last = mem_cycle;
        m_r_beats++;
      end
    end
    mem_cycle++;
  end

  // ---------------------------------------------------------------------------
  // Tests
  // ---------------------------------------------------------------------------
  initial begin
    axi_txn      write_txn;
    axi_txn      read_txn;
    logic [31:0] exp[];
    bit          randomize_ok;
    axi_txn      rand_wr;
    axi_txn      rand_rd;
    bit          ok_wr;
    bit          ok_rd;
    bit          legal_only_run;
    string       cov_record_file;

    if ($test$plusargs("DUMP")) begin       // waveforms only on request (regressions skip them)
      $dumpfile("tb_top.vcd");
      $dumpvars(0, tb_top);
    end

    mon2sb  = new();
    bfm     = new(axi);
    mon     = new(axi, mon2sb);
    sb      = new(mon2sb);
    cov     = new();
    sb.cov  = cov;
    if ($value$plusargs("COV_RECORD=%s", cov_record_file))   // regression: keep every coverage sample
      cov.open_record(cov_record_file);
    mon.run();
    fork sb.run(); join_none

    // Reset: low for 4 cycles, released on a falling edge (away from the DUT's sampling edge)
    repeat (4) @(negedge clk);
    rst_n = 1'b1;
    repeat (2) @(negedge clk);
    repeat (3) @(posedge mem_clk);          // mem_clk reset synchronizer released too
    @(negedge clk);

    // T1: INCR write of 4 beats, read back
    write_txn = new();
    write_txn.setup(1, 4'h5, 16'h0100, 8'd3, BURST_INCR);
    write_txn.fill_data(32'hA000_0000, 4'b1111);
    do_write(write_txn);
    check(write_txn.resp === RESP_OKAY, "T1: BRESP must be OKAY");
    check(write_txn.resp_id === 4'h5,   "T1: BID must echo the AWID");
    exp = new[4];
    foreach (exp[i]) exp[i] = 32'hA000_0000 + i;
    read_expect(4'h5, 16'h0100, 8'd3, BURST_INCR, exp);

    // T2: byte strobes: with strobe 0101 only byte lanes 0 and 2 of an all-ones word change
    write_txn = new();
    write_txn.setup(1, 4'h1, 16'h0200, 8'd0, BURST_INCR);
    write_txn.fill_data(32'hFFFF_FFFF, 4'b1111);
    do_write(write_txn);
    write_txn = new();
    write_txn.setup(1, 4'h2, 16'h0200, 8'd0, BURST_INCR);
    write_txn.fill_data(32'h1122_3344, 4'b0101);
    do_write(write_txn);
    exp = new[1];
    exp[0] = 32'hFF22_FF44;
    read_expect(4'h2, 16'h0200, 8'd0, BURST_INCR, exp);

    // T3: illegal requests get SLVERR, and an illegal write must not change the memory
    write_txn = new();
    write_txn.setup(1, 4'h3, 16'h0300, 8'd1, BURST_INCR);
    write_txn.fill_data(32'h0C0F_FEE0, 4'b1111);
    do_write(write_txn);                                    // known data at 0x300 and 0x304
    write_txn = new();
    write_txn.setup(1, 4'h4, 16'h0300, 8'd1, BURST_INCR);
    write_txn.size = 3'd1;                                  // 2 bytes per beat is not supported
    write_txn.fill_data(32'hBAD0_0000, 4'b1111);
    do_write(write_txn);
    check(write_txn.resp === RESP_SLVERR, "T3: bad AWSIZE must give SLVERR");
    exp = new[2];
    exp[0] = 32'h0C0F_FEE0;
    exp[1] = 32'h0C0F_FEE1;
    read_expect(4'h3, 16'h0300, 8'd1, BURST_INCR, exp);   // must be unchanged
    read_txn = new();
    read_txn.setup(0, 4'h6, 16'h4000, 8'd2, BURST_INCR);            // first address past the SRAM
    do_read(read_txn);
    check(read_txn.resp === RESP_SLVERR, "T3: out-of-range read must give SLVERR");
    check(read_txn.data.size() == 3,     "T3: an illegal read still returns len + 1 beats");
    foreach (read_txn.data[i])
      check(read_txn.data[i] === 32'h0, "T3: illegal read data must be 0");

    // T4: slow master: W starts with AW, gaps between W beats, delayed B and R, RREADY held high
    write_txn = new();
    write_txn.setup(1, 4'hA, 16'h0800, 8'd7, BURST_INCR);
    write_txn.fill_data(32'hD000_0000, 4'b1111);
    write_txn.w_early    = 1;
    write_txn.w_gap      = 1;
    write_txn.resp_delay = 3;
    write_txn.addr_delay = 2;
    do_write(write_txn);
    check(write_txn.resp === RESP_OKAY, "T4: BRESP must be OKAY");
    exp = new[8];
    foreach (exp[i]) exp[i] = 32'hD000_0000 + i;
    read_txn = new();
    read_txn.setup(0, 4'hB, 16'h0800, 8'd7, BURST_INCR);
    read_txn.r_ready_early = 1;
    do_read(read_txn);
    foreach (exp[i])
      check(read_txn.data[i] === exp[i],
            $sformatf("T4: beat %0d expected %h got %h", i, exp[i], read_txn.data[i]));

    // T5: random data and timing, request fields fixed by an inline constraint
    write_txn = new();
    randomize_ok = write_txn.randomize() with {
      is_write == 1;  id == 4'h9;  addr == 16'h0500;  len == 3;  size == 3'd2;  burst == BURST_INCR;
      foreach (strb[i]) strb[i] == 4'b1111;
    };
    check(randomize_ok, "T5: randomize() failed");
    do_write(write_txn);
    check(write_txn.resp === RESP_OKAY, "T5: BRESP must be OKAY");
    exp = new[4];
    foreach (exp[i]) exp[i] = write_txn.data[i];
    read_expect(4'h9, 16'h0500, 8'd3, BURST_INCR, exp);

    // T6: write and read at the same time (different channels, different addresses)
    write_txn = new();
    write_txn.setup(1, 4'hC, 16'h0900, 8'd3, BURST_WRAP);
    write_txn.fill_data(32'hE000_0000, 4'b1111);
    read_txn = new();
    read_txn.setup(0, 4'hD, 16'h0100, 8'd3, BURST_INCR);            // data written by T1
    fork
      bfm.write(write_txn);
      bfm.read(read_txn);
    join
    cov.sample_timing(write_txn);
    cov.sample_timing(read_txn);
    foreach (read_txn.data[i])
      check(read_txn.data[i] === 32'hA000_0000 + i, "T6: concurrent read data");

    // T7: first and last word of the memory (also a burst that ends on the last word)
    write_txn = new();
    write_txn.setup(1, 4'h1, 16'h0000, 8'd0, BURST_INCR);
    write_txn.fill_data(32'h1111_0000, 4'b1111);
    do_write(write_txn);
    exp = new[1];
    exp[0] = 32'h1111_0000;
    read_expect(4'h1, 16'h0000, 8'd0, BURST_INCR, exp);
    write_txn = new();
    write_txn.setup(1, 4'h2, 16'h3FFC, 8'd0, BURST_INCR);
    write_txn.fill_data(32'h2222_0000, 4'b1111);
    do_write(write_txn);
    exp = new[1];
    exp[0] = 32'h2222_0000;
    read_expect(4'h2, 16'h3FFC, 8'd0, BURST_INCR, exp);
    write_txn = new();
    write_txn.setup(1, 4'h3, 16'h3FF8, 8'd1, BURST_INCR);
    write_txn.fill_data(32'h3333_0000, 4'b1111);
    do_write(write_txn);
    exp = new[2];
    exp[0] = 32'h3333_0000;
    exp[1] = 32'h3333_0001;
    read_expect(4'h3, 16'h3FF8, 8'd1, BURST_INCR, exp);

    // T11: performance: a 16-beat write and a 16-beat read with no master-side delays
    write_txn = new();
    write_txn.setup(1, 4'hE, 16'h2000, 8'd15, BURST_INCR);
    write_txn.fill_data(32'h5000_0000, 4'b1111);
    write_txn.w_early = 1;                                  // W starts together with AW
    perf_clear();
    perf_phase = 1;
    do_write(write_txn);
    perf_phase = 0;
    check(write_txn.resp === RESP_OKAY, "T11: BRESP must be OKAY");
    read_txn = new();
    read_txn.setup(0, 4'hE, 16'h2000, 8'd15, BURST_INCR);
    read_txn.r_ready_early = 1;                             // RREADY high for the whole burst
    perf_phase = 2;
    do_read(read_txn);
    perf_phase = 0;
    foreach (read_txn.data[i])
      check(read_txn.data[i] === 32'h5000_0000 + i, $sformatf("T11: beat %0d", i));
    $display("performance (clk 10.0 ns, mem_clk %0.1f ns), 16-beat bursts:", mem_period);
    $display("  write: %0.2f W beats per clk cycle, BVALID %0d clk cycles after the AW handshake",
             real'(p_w_beats) / real'(p_w_last - p_w_first + 1), p_bvalid - p_aw);
    $display("  read : first RVALID %0d clk cycles after the AR handshake, %0.2f R beats per clk cycle",
             p_rvalid - p_ar, real'(p_r_beats) / real'(p_r_last - p_r_first + 1));
    $display("  slave alone (mem_clk side): first RVALID %0d mem_clk cycles after AR, %0.2f R beats per mem_clk cycle",
             m_rvalid - m_ar, real'(m_r_beats) / real'(m_r_last - m_r_first + 1));

    // T10: every kind of illegal request, once as a write and once as a read
    for (int k = ERR_SIZE; k <= ERR_RANGE; k++) begin
      illegal_request(1, err_kind_e'(k));
      illegal_request(0, err_kind_e'(k));
    end

    // T8: constrained-random transactions, one at a time (+LEGAL_ONLY removes illegal requests).
    // The scoreboard decides what each one should have returned.
    legal_only_run = $test$plusargs("LEGAL_ONLY");
    repeat (N_RANDOM) begin
      rand_wr = new();
      rand_wr.legal_only = legal_only_run;
      ok_wr = rand_wr.randomize();
      check(ok_wr, "T8: randomize() failed");
      if (ok_wr) begin
        if (rand_wr.is_write) do_write(rand_wr);
        else                  do_read(rand_wr);
      end
    end

    // T9: a random write in the lower half and a random read in the upper half at the same time
    repeat (N_PAIRS) begin
      rand_wr = new();
      rand_rd = new();
      rand_wr.legal_only = legal_only_run;
      rand_rd.legal_only = legal_only_run;
      ok_wr = rand_wr.randomize() with { is_write == 1; addr <  16'h2000; };
      ok_rd = rand_rd.randomize() with { is_write == 0; addr >= 16'h2000; };
      check(ok_wr && ok_rd, "T9: randomize() failed");
      if (ok_wr && ok_rd) begin
        fork
          bfm.write(rand_wr);
          bfm.read(rand_rd);
        join
        cov.sample_timing(rand_wr);
        cov.sample_timing(rand_rd);
      end
    end

    // BFM, monitor and scoreboard must have seen the same number of transactions
    repeat (5) @(negedge clk);
    check(bfm.n_wr == mon.n_wr,
          $sformatf("write count: BFM %0d, monitor %0d", bfm.n_wr, mon.n_wr));
    check(bfm.n_rd == mon.n_rd,
          $sformatf("read count: BFM %0d, monitor %0d", bfm.n_rd, mon.n_rd));

    check(sb.n_wr == bfm.n_wr,
          $sformatf("write count: BFM %0d, scoreboard %0d", bfm.n_wr, sb.n_wr));
    check(sb.n_rd == bfm.n_rd,
          $sformatf("read count: BFM %0d, scoreboard %0d", bfm.n_rd, sb.n_rd));

    cov.report();
    cov.close_record();
    $display("transactions: %0d writes, %0d reads", bfm.n_wr, bfm.n_rd);
    $display("scoreboard: %0d checks, %0d errors", sb.n_checks, sb.n_errors);
    $display("assertions: %0d failures (slave %0d, bridge AXI side %0d, FIFOs %0d)",
             sva_failures(), dut.u_core.u_sva.n_fail, dut.u_sva_outer.n_fail,
             sva_failures() - dut.u_core.u_sva.n_fail - dut.u_sva_outer.n_fail);
    $display("%0d checks, %0d errors", checks, errors);
    if (errors == 0 && sb.n_errors == 0 && sva_failures() == 0) $display("ALL TESTS PASSED");
    $finish;
  end

  // Watchdog: end the run if the DUT hangs
  initial begin
    #WATCHDOG_TIME;
    $display("TIMEOUT");
    $finish;
  end

endmodule
