// Functional coverage: which kinds of transactions the test has actually exercised.
// Sampled by the scoreboard once per completed transaction.
class axi_cov;

  // Values copied from the transaction, so the covergroups read plain variables
  bit          is_write_v;
  logic [1:0]  burst_v;
  logic [7:0]  len_v;
  logic [1:0]  resp_v;
  logic [3:0]  id_v;
  bit          overlap_v;
  err_kind_e   kind_v;
  bit          wrap_legal_v;     // legal WRAP burst: sample the wrap bins
  int          wrap_pos_v;       // 0: starts at container base, 1: middle, 2: last word
  bit          edge_legal_v;     // legal request: sample the address-edge bins
  int          edge_v;           // 1: starts at 0x0000, 2: last beat is 0x3FFC
  logic [3:0]  beat_strb_v;

  // Beats = len + 1, so len 0 is one beat, len 1..3 is 2-4 beats, and so on
  covergroup cg;
    option.per_instance = 1;

    cp_dir:   coverpoint is_write_v { bins read = {0}; bins write = {1}; }
    cp_burst: coverpoint burst_v {
      bins fixed = {2'b00};  bins incr = {2'b01};  bins wrap = {2'b10};  bins reserved = {2'b11};
    }
    cp_len: coverpoint len_v {
      bins beats_1    = {0};
      bins beats_2_4  = {[1:3]};
      bins beats_5_8  = {[4:7]};
      bins beats_9_16 = {[8:15]};
      bins too_long   = {[16:255]};
    }
    cp_resp: coverpoint resp_v { bins okay = {2'b00}; bins slverr = {2'b10}; }
    cp_err:  coverpoint kind_v {
      bins none = {ERR_NONE};
      bins err[] = {[ERR_SIZE:ERR_RANGE]};
    }

    // Direction x burst type x length
    cx_dir_burst_len: cross cp_dir, cp_burst, cp_len {
      // A reserved burst or a WRAP is only ever built with len <= 15
      ignore_bins no_long_reserved = binsof(cp_burst.reserved) && binsof(cp_len.too_long);
      ignore_bins no_long_wrap     = binsof(cp_burst.wrap)     && binsof(cp_len.too_long);
    }

    // Response code x error kind, and error kind x direction
    cx_resp_err: cross cp_resp, cp_err {
      ignore_bins okay_with_error = binsof(cp_resp.okay)   && !binsof(cp_err.none);
      ignore_bins error_but_okay  = binsof(cp_resp.slverr) &&  binsof(cp_err.none);
    }
    cx_err_dir: cross cp_err, cp_dir;

    // Legal WRAP: container length x where the burst starts inside the container
    cp_wrap_len: coverpoint len_v iff (wrap_legal_v) {
      bins words_2 = {1};  bins words_4 = {3};  bins words_8 = {7};  bins words_16 = {15};
    }
    cp_wrap_pos: coverpoint wrap_pos_v iff (wrap_legal_v) {
      bins first = {0};  bins middle = {1};  bins last = {2};
    }
    cx_wrap: cross cp_wrap_len, cp_wrap_pos {
      ignore_bins two_words_have_no_middle = binsof(cp_wrap_len.words_2) && binsof(cp_wrap_pos.middle);
    }

    // First word and last word of the memory
    cp_edge: coverpoint edge_v iff (edge_legal_v) {
      bins at_0x0000 = {1};  bins ends_at_0x3FFC = {2};
    }

    // A read and a write in flight at the same time
    cp_overlap: coverpoint overlap_v { bins alone = {0}; bins read_and_write = {1}; }

    cp_id: coverpoint id_v { bins ids[4] = {[0:15]}; }
  endgroup

  // One sample per write beat
  covergroup cg_strb;
    option.per_instance = 1;
    cp_strb: coverpoint beat_strb_v {
      bins full   = {4'hF};
      bins none   = {4'h0};
      bins single[] = {4'h1, 4'h2, 4'h4, 4'h8};
      bins other  = default;
    }
  endgroup

  // What the master (BFM) did: its timing knobs. The monitor cannot see these, so tb_top
  // samples this group with the BFM's own transaction.
  bit          timing_is_write;
  int unsigned addr_delay_v;
  int unsigned resp_delay_v;
  bit          w_early_v;
  bit          r_early_v;

  covergroup cg_timing;
    option.per_instance = 1;
    cp_addr_delay: coverpoint addr_delay_v { bins none = {0}; bins some = {[1:3]}; }
    cp_resp_delay: coverpoint resp_delay_v { bins none = {0}; bins some = {[1:3]}; }
    cp_w_early:    coverpoint w_early_v iff (timing_is_write);
    cp_r_early:    coverpoint r_early_v iff (!timing_is_write);
  endgroup

  // Optional record of every sample, written as text so a regression can merge
  // coverage across runs by replaying all records into one axi_cov (cov_replay.sv)
  int rec_fd = 0;

  function void open_record(string fname);
    rec_fd = $fopen(fname, "w");
    if (rec_fd == 0) $error("axi_cov: cannot open %s", fname);
  endfunction

  function void close_record();
    if (rec_fd != 0) $fclose(rec_fd);
    rec_fd = 0;
  endfunction

  function new();
    cg        = new();
    cg_strb   = new();
    cg_timing = new();
  endfunction

  // Record line: T is_write addr_delay resp_delay w_early r_ready_early
  function void sample_timing(axi_txn t);
    if (rec_fd != 0)
      $fdisplay(rec_fd, "T %0d %0d %0d %0d %0d",
                t.is_write, t.addr_delay, t.resp_delay, t.w_early, t.r_ready_early);
    timing_is_write = t.is_write;
    addr_delay_v    = t.addr_delay;
    resp_delay_v    = t.resp_delay;
    w_early_v       = t.w_early;
    r_early_v       = t.r_ready_early;
    cg_timing.sample();
  endfunction

  // Record line: S is_write burst len resp id overlapped kind addr n_strb strb0 strb1 ...
  function void sample(axi_txn t, err_kind_e kind);
    int unsigned words;
    bit          legal;
    string       rec;

    if (rec_fd != 0) begin
      rec = $sformatf("S %0d %0d %0d %0d %0d %0d %0d %0d %0d",
                      t.is_write, t.burst, t.len, t.resp, t.id, t.overlapped, kind, t.addr,
                      t.is_write ? t.strb.size() : 0);
      if (t.is_write) foreach (t.strb[i]) rec = {rec, $sformatf(" %0d", t.strb[i])};
      $fdisplay(rec_fd, "%s", rec);
    end

    legal        = (kind == ERR_NONE);
    is_write_v   = t.is_write;
    burst_v      = t.burst;
    len_v        = t.len;
    resp_v       = t.resp;
    id_v         = t.id;
    overlap_v    = t.overlapped;
    kind_v       = kind;

    // Position of the start address inside the WRAP container
    words        = t.len + 1;
    wrap_legal_v = legal && (t.burst == 2'b10);
    wrap_pos_v   = 1;
    if (wrap_legal_v) begin
      if (((t.addr >> 2) % words) == 0)          wrap_pos_v = 0;
      else if (((t.addr >> 2) % words) == t.len) wrap_pos_v = 2;
    end

    // Address edges (FIXED and INCR only; the last beat of a WRAP is not simply addr + 4 * len)
    edge_legal_v = legal;
    edge_v       = 0;
    if (t.addr == 16'h0000) edge_v = 1;
    if ((t.burst == 2'b01 && t.addr + 4 * t.len == 16'h3FFC) ||
        (t.burst == 2'b00 && t.addr == 16'h3FFC))             edge_v = 2;

    cg.sample();
    if (t.is_write)
      foreach (t.strb[i]) begin
        beat_strb_v = t.strb[i];
        cg_strb.sample();
      end
  endfunction

  function void report();
    $display("functional coverage: transactions %0.1f%%, byte strobes %0.1f%%",
             cg.get_inst_coverage(), cg_strb.get_inst_coverage());
    $display("  dir %0.1f  burst %0.1f  len %0.1f  resp %0.1f  err %0.1f  id %0.1f",
             cg.cp_dir.get_inst_coverage(), cg.cp_burst.get_inst_coverage(),
             cg.cp_len.get_inst_coverage(), cg.cp_resp.get_inst_coverage(),
             cg.cp_err.get_inst_coverage(), cg.cp_id.get_inst_coverage());
    $display("  dir x burst x len %0.1f  resp x err %0.1f  err x dir %0.1f",
             cg.cx_dir_burst_len.get_inst_coverage(), cg.cx_resp_err.get_inst_coverage(),
             cg.cx_err_dir.get_inst_coverage());
    $display("  wrap len x position %0.1f  address edge %0.1f  overlap %0.1f",
             cg.cx_wrap.get_inst_coverage(), cg.cp_edge.get_inst_coverage(),
             cg.cp_overlap.get_inst_coverage());
    $display("  master timing %0.1f  (addr delay %0.1f  resp delay %0.1f  w_early %0.1f  r_early %0.1f)",
             cg_timing.get_inst_coverage(), cg_timing.cp_addr_delay.get_inst_coverage(),
             cg_timing.cp_resp_delay.get_inst_coverage(), cg_timing.cp_w_early.get_inst_coverage(),
             cg_timing.cp_r_early.get_inst_coverage());
  endfunction

endclass
