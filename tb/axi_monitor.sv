// Passive monitor: rebuilds each completed transaction from the handshakes on the bus
// and sends it to a mailbox for checking.
class axi_monitor;

  virtual axi_if     vif;
  mailbox #(axi_txn) mon2sb;
  int unsigned       n_wr = 0;
  int unsigned       n_rd = 0;
  axi_txn            cur_wr;       // write / read in flight, used to flag overlap
  axi_txn            cur_rd;

  function new(virtual axi_if vif, mailbox #(axi_txn) mon2sb);
    this.vif    = vif;
    this.mon2sb = mon2sb;
  endfunction

  // Start both collector threads in the background and return immediately
  task run();
    fork
      mon_write();
      mon_read();
    join_none
  endtask

  // A transfer happens at an edge where VALID and READY were both high just before it
  protected function bit hs(logic valid, logic ready);
    return (valid === 1'b1) && (ready === 1'b1);
  endfunction

  // Start a write transaction object (on the first AW or W handshake, whichever comes first)
  protected function axi_txn start_write();
    axi_txn t = new();                 // new object per transaction: the mailbox stores handles
    t.is_write = 1;
    cur_wr     = t;
    if (cur_rd != null) begin cur_rd.overlapped = 1; t.overlapped = 1; end
    return t;
  endfunction

  // Write transaction: AW handshake, W beats up to WLAST, B handshake.
  // AW and W are independent channels: W beats may be accepted before the AW
  // handshake or at the same edge, so every edge checks all three channels.
  // (One write at a time: the BFM waits for B before starting the next write.)
  protected task mon_write();
    axi_txn      t;
    logic [31:0] data_q[$];
    logic [3:0]  strb_q[$];
    bit          aw_seen;
    bit          wlast_seen;
    t = null;  aw_seen = 0;  wlast_seen = 0;
    forever begin
      @(vif.mon_cb);
      if (hs(vif.mon_cb.awvalid, vif.mon_cb.awready)) begin
        if (t == null) t = start_write();
        t.id     = vif.mon_cb.awid;
        t.addr   = vif.mon_cb.awaddr;
        t.len    = vif.mon_cb.awlen;
        t.size   = vif.mon_cb.awsize;
        t.burst  = vif.mon_cb.awburst;
        aw_seen  = 1;
      end
      if (hs(vif.mon_cb.wvalid, vif.mon_cb.wready)) begin
        if (t == null) t = start_write();
        data_q.push_back(vif.mon_cb.wdata);
        strb_q.push_back(vif.mon_cb.wstrb);
        if (vif.mon_cb.wlast === 1'b1) wlast_seen = 1;
      end
      if (hs(vif.mon_cb.bvalid, vif.mon_cb.bready)) begin
        if (t == null || !aw_seen || !wlast_seen) begin
          $error("monitor: B handshake before both AW and WLAST were seen");
        end else begin
          t.data    = data_q;
          t.strb    = strb_q;
          t.resp_id = vif.mon_cb.bid;
          t.resp    = vif.mon_cb.bresp;
          mon2sb.put(t);
          n_wr++;
        end
        cur_wr = null;
        t      = null;
        data_q.delete();
        strb_q.delete();
        aw_seen    = 0;
        wlast_seen = 0;
      end
    end
  endtask

  // Read transaction: AR handshake, R beats up to RLAST
  protected task mon_read();
    axi_txn      t;
    logic [31:0] data_q[$];
    forever begin
      do @(vif.mon_cb); while (!hs(vif.mon_cb.arvalid, vif.mon_cb.arready));
      t = new();
      t.is_write = 0;
      cur_rd     = t;
      if (cur_wr != null) begin cur_wr.overlapped = 1; t.overlapped = 1; end
      t.id       = vif.mon_cb.arid;
      t.addr     = vif.mon_cb.araddr;
      t.len      = vif.mon_cb.arlen;
      t.size     = vif.mon_cb.arsize;
      t.burst    = vif.mon_cb.arburst;
      data_q.delete();
      forever begin
        do @(vif.mon_cb); while (!hs(vif.mon_cb.rvalid, vif.mon_cb.rready));
        if (data_q.size() == 0) begin    // response fields come from the first beat
          t.resp_id = vif.mon_cb.rid;
          t.resp    = vif.mon_cb.rresp;
        end
        data_q.push_back(vif.mon_cb.rdata);
        if (vif.mon_cb.rlast === 1'b1) break;
      end
      t.data = data_q;
      cur_rd = null;
      mon2sb.put(t);
      n_rd++;
    end
  endtask

endclass
