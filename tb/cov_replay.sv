// Coverage replay: merges functional coverage from several regression runs.
// Each run of tb_top with +COV_RECORD=<file> writes every coverage sample as one text line.
// This top reads the concatenated records (+COV_IN=<file>) and feeds them into one axi_cov,
// so the original covergroups compute the merged coverage.
// (Used because the only IMC on the server is too old to read Xcelium 25.09 databases.)
module cov_replay;
  import axi_pkg::*;
  import axi_tb_pkg::*;

  initial begin
    string  fname;
    string  tag;
    int     fd;
    int     code;
    int     n_txn  = 0;
    int     n_time = 0;
    int     is_write;
    int     burst;
    int     len;
    int     resp;
    int     id;
    int     overlapped;
    int     kind;
    int     addr;
    int     n_strb;
    int     strb;
    int     addr_delay;
    int     resp_delay;
    int     w_early;
    int     r_early;
    axi_txn t;
    axi_cov cov;

    if (!$value$plusargs("COV_IN=%s", fname)) $fatal(1, "cov_replay: give +COV_IN=<record file>");
    fd = $fopen(fname, "r");
    if (fd == 0) $fatal(1, "cov_replay: cannot open %s", fname);
    cov = new();

    forever begin
      code = $fscanf(fd, "%s", tag);
      if (code != 1) break;                                // end of file
      t = new();
      if (tag == "S") begin                                // one transaction sample
        code = $fscanf(fd, "%d %d %d %d %d %d %d %d %d",
                       is_write, burst, len, resp, id, overlapped, kind, addr, n_strb);
        t.is_write   = is_write;
        t.burst      = burst;
        t.len        = len;
        t.resp       = resp;
        t.id         = id;
        t.overlapped = overlapped;
        t.addr       = addr;
        t.strb       = new[n_strb];
        for (int i = 0; i < n_strb; i++) begin
          code      = $fscanf(fd, "%d", strb);
          t.strb[i] = strb;
        end
        cov.sample(t, err_kind_e'(kind));
        n_txn++;
      end else if (tag == "T") begin                       // one master-timing sample
        code = $fscanf(fd, "%d %d %d %d %d", is_write, addr_delay, resp_delay, w_early, r_early);
        t.is_write      = is_write;
        t.addr_delay    = addr_delay;
        t.resp_delay    = resp_delay;
        t.w_early       = w_early;
        t.r_ready_early = r_early;
        cov.sample_timing(t);
        n_time++;
      end else begin
        $fatal(1, "cov_replay: unknown record type '%s'", tag);
      end
    end
    $fclose(fd);

    $display("replayed %0d transaction samples and %0d timing samples from %s", n_txn, n_time, fname);
    cov.report();
    $finish;
  end

endmodule
