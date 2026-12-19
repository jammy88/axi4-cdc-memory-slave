// Scoreboard: independent reference model of the AXI4 memory slave.
// Takes each completed transaction from the monitor and checks it against its own prediction.
class scoreboard;

  mailbox #(axi_txn) mon2sb;
  logic [31:0]       ref_mem [0:4095];   // 16KB = 4096 words
  int unsigned       n_checks = 0;
  int unsigned       n_errors = 0;
  int unsigned       n_wr     = 0;
  int unsigned       n_rd     = 0;
  axi_cov            cov;                // optional: sampled after every checked transaction

  function new(mailbox #(axi_txn) mon2sb);
    this.mon2sb = mon2sb;
    for (int i = 0; i < 4096; i++) ref_mem[i] = '0;
  endfunction

  // Record one check; print the message when it fails
  protected function void check(bit cond, string msg);
    n_checks++;
    if (!cond) begin
      n_errors++;
      $display("FAIL @%0t: %s", $time, msg);
    end
  endfunction

  // Address of the beat after the current one (FIXED / INCR / WRAP)
  protected function logic [15:0] next_beat_addr(logic [15:0] addr,
                                                 logic [7:0]  len,
                                                 logic [1:0]  burst);
    int unsigned container_bytes;
    int unsigned container_base;
    int unsigned candidate;

    case (burst)
      BURST_INCR: return addr + 16'd4;
      BURST_WRAP: begin
        // Round down to the container start with plain divide/multiply (no bit masks)
        container_bytes = (len + 1) * 4;
        container_base  = (addr / container_bytes) * container_bytes;
        candidate       = addr + 4;
        if (candidate == container_base + container_bytes) candidate = container_base;
        return candidate[15:0];
      end
      default: return addr;   // FIXED (and the reserved type, which is illegal anyway)
    endcase
  endfunction

  // First reason the request is illegal, or ERR_NONE (walks every beat)
  protected function err_kind_e error_kind(axi_txn t);
    logic [15:0] beat_addr;

    // Checks that need no address walk
    if (t.size !== 3'd2)       return ERR_SIZE;
    if (t.len > 15)            return ERR_LEN;
    if (t.burst === 2'b11)     return ERR_BURST;
    if (t.addr[1:0] !== 2'b00) return ERR_ALIGN;
    if (t.burst === BURST_WRAP &&
        !(t.len == 1 || t.len == 3 || t.len == 7 || t.len == 15)) return ERR_WRAP_LEN;

    // Walk every beat: stay inside 16KB, and INCR must not leave its 4KB block
    beat_addr = t.addr;
    for (int unsigned i = 0; i <= t.len; i++) begin
      if (beat_addr > 16'h3FFF) return ERR_RANGE;
      if (t.burst === BURST_INCR && beat_addr[15:12] !== t.addr[15:12]) return ERR_4KB;
      beat_addr = next_beat_addr(beat_addr, t.len, t.burst);
    end
    return ERR_NONE;
  endfunction

  protected task check_write(axi_txn t);
    bit          legal;
    err_kind_e   kind;
    bit          shape_ok;      // data/strb hold len + 1 beats, so indexing is safe
    logic [15:0] beat_addr;
    int unsigned word_addr;

    n_wr++;
    kind     = error_kind(t);
    legal    = (kind == ERR_NONE);
    shape_ok = (t.data.size() == t.len + 1) && (t.strb.size() == t.len + 1);

    check(shape_ok, $sformatf("write beat count: %s", t.convert2string()));
    check(t.resp_id === t.id, $sformatf("BID %h != AWID %h", t.resp_id, t.id));
    check(t.resp === (legal ? RESP_OKAY : RESP_SLVERR),
          $sformatf("BRESP %b, legal=%0b: %s", t.resp, legal, t.convert2string()));

    // Only a legal write changes memory; each byte lane follows its strobe bit
    if (legal && shape_ok) begin
      beat_addr = t.addr;
      for (int unsigned i = 0; i <= t.len; i++) begin
        word_addr = beat_addr[13:2];
        for (int b = 0; b < 4; b++)
          if (t.strb[i][b]) ref_mem[word_addr][8*b +: 8] = t.data[i][8*b +: 8];
        beat_addr = next_beat_addr(beat_addr, t.len, t.burst);
      end
    end
    if (cov != null) cov.sample(t, kind);
  endtask

  protected task check_read(axi_txn t);
    bit          legal;
    err_kind_e   kind;
    logic [31:0] expected;
    logic [15:0] beat_addr;

    n_rd++;
    kind  = error_kind(t);
    legal = (kind == ERR_NONE);

    check(t.resp_id === t.id, $sformatf("RID %h != ARID %h", t.resp_id, t.id));
    check(t.resp === (legal ? RESP_OKAY : RESP_SLVERR),
          $sformatf("RRESP %b, legal=%0b: %s", t.resp, legal, t.convert2string()));
    check(t.data.size() == t.len + 1, $sformatf("read beat count: %s", t.convert2string()));

    // Legal: data comes from ref_mem. Illegal: the slave returns zeros.
    beat_addr = t.addr;
    for (int unsigned i = 0; i < t.data.size(); i++) begin
      expected = legal ? ref_mem[beat_addr[13:2]] : 32'h0;
      check(t.data[i] === expected,
            $sformatf("RDATA beat %0d @%h: got %h, expected %h", i, beat_addr, t.data[i], expected));
      beat_addr = next_beat_addr(beat_addr, t.len, t.burst);
    end
    if (cov != null) cov.sample(t, kind);
  endtask

  task run();
    axi_txn t;
    forever begin
      mon2sb.get(t);
      if (t.is_write) check_write(t);
      else            check_read(t);
    end
  endtask

endclass
