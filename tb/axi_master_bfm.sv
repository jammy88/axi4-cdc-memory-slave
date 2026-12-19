// AXI master bus-functional model: turns an axi_txn into pin activity.
// One write and one read can run at the same time (they use different channels).
class axi_master_bfm;

  // Values driven on an idle channel, so a DUT that uses a payload without VALID gets garbage
  localparam logic [3:0]  POISON_ID    = 4'hE;
  localparam logic [15:0] POISON_ADDR  = 16'h3C3C;
  localparam logic [7:0]  POISON_LEN   = 8'd1;
  localparam logic [2:0]  POISON_SIZE  = 3'd5;
  localparam logic [1:0]  POISON_BURST = 2'b11;
  localparam logic [31:0] POISON_DATA  = 32'hDEAD_BEEF;
  localparam logic [3:0]  POISON_STRB  = 4'b1111;

  virtual axi_if vif;
  int unsigned   n_wr = 0;   // completed writes
  int unsigned   n_rd = 0;   // completed reads

  function new(virtual axi_if vif);
    this.vif = vif;
  endfunction

  // Write: AW, then W beats, then B. With w_early the W channel starts together with AW.
  task write(axi_txn t);
    if (t.data.size() != t.len + 1 || t.strb.size() != t.len + 1)
      $fatal(1, "BFM: write data/strb arrays must have len + 1 entries");
    if (t.w_early) begin
      fork
        drive_aw(t);
        drive_w(t);
      join
    end else begin
      drive_aw(t);
      drive_w(t);
    end
    recv_b(t);
    n_wr++;
  endtask

  // Read: AR, then len + 1 R beats
  task read(axi_txn t);
    t.data = new[t.len + 1];
    if (t.r_ready_early) vif.drv_cb.rready <= 1'b1;
    drive_ar(t);
    for (int i = 0; i <= t.len; i++) begin
      if (!t.r_ready_early) begin
        do @(vif.drv_cb); while (!vif.drv_cb.rvalid);       // wait for RVALID
        repeat (t.resp_delay) @(vif.drv_cb);
        vif.drv_cb.rready <= 1'b1;
      end
      do @(vif.drv_cb); while (!vif.drv_cb.rvalid);         // this edge is the R handshake
      t.data[i] = vif.drv_cb.rdata;
      if (i == 0) begin
        t.resp_id = vif.drv_cb.rid;
        t.resp    = vif.drv_cb.rresp;
      end
      if (!t.r_ready_early) vif.drv_cb.rready <= 1'b0;
    end
    if (t.r_ready_early) vif.drv_cb.rready <= 1'b0;
    n_rd++;
  endtask

  // ---------------------------------------------------------------------------
  // Channel drivers. Each one starts with @(vif.drv_cb) so its first drive is edge-aligned.
  // ---------------------------------------------------------------------------
  protected task drive_aw(axi_txn t);
    repeat (t.addr_delay) @(vif.drv_cb);
    @(vif.drv_cb);
    vif.drv_cb.awvalid <= 1'b1;
    vif.drv_cb.awid    <= t.id;
    vif.drv_cb.awaddr  <= t.addr;
    vif.drv_cb.awlen   <= t.len;
    vif.drv_cb.awsize  <= t.size;
    vif.drv_cb.awburst <= t.burst;
    do @(vif.drv_cb); while (!vif.drv_cb.awready);          // this edge is the AW handshake
    park_aw();
  endtask

  protected task drive_w(axi_txn t);
    @(vif.drv_cb);
    for (int i = 0; i <= t.len; i++) begin
      vif.drv_cb.wvalid <= 1'b1;
      vif.drv_cb.wdata  <= t.data[i];
      vif.drv_cb.wstrb  <= t.strb[i];
      vif.drv_cb.wlast  <= (i == t.len);
      do @(vif.drv_cb); while (!vif.drv_cb.wready);         // this edge is the W handshake
      if (t.w_gap > 0 && i != t.len) begin
        park_w();
        repeat (t.w_gap) @(vif.drv_cb);
      end
    end
    park_w();
  endtask

  protected task recv_b(axi_txn t);
    do @(vif.drv_cb); while (!vif.drv_cb.bvalid);           // wait for BVALID
    repeat (t.resp_delay) @(vif.drv_cb);
    vif.drv_cb.bready <= 1'b1;
    do @(vif.drv_cb); while (!vif.drv_cb.bvalid);           // this edge is the B handshake
    t.resp_id = vif.drv_cb.bid;
    t.resp    = vif.drv_cb.bresp;
    vif.drv_cb.bready <= 1'b0;
  endtask

  protected task drive_ar(axi_txn t);
    repeat (t.addr_delay) @(vif.drv_cb);
    @(vif.drv_cb);
    vif.drv_cb.arvalid <= 1'b1;
    vif.drv_cb.arid    <= t.id;
    vif.drv_cb.araddr  <= t.addr;
    vif.drv_cb.arlen   <= t.len;
    vif.drv_cb.arsize  <= t.size;
    vif.drv_cb.arburst <= t.burst;
    do @(vif.drv_cb); while (!vif.drv_cb.arready);          // this edge is the AR handshake
    park_ar();
  endtask

  // ---------------------------------------------------------------------------
  // Idle channel: VALID low, payload replaced by poison values
  // ---------------------------------------------------------------------------
  protected task park_aw();
    vif.drv_cb.awvalid <= 1'b0;
    vif.drv_cb.awid    <= POISON_ID;
    vif.drv_cb.awaddr  <= POISON_ADDR;
    vif.drv_cb.awlen   <= POISON_LEN;
    vif.drv_cb.awsize  <= POISON_SIZE;
    vif.drv_cb.awburst <= POISON_BURST;
  endtask

  protected task park_w();
    vif.drv_cb.wvalid <= 1'b0;
    vif.drv_cb.wlast  <= 1'b0;
    vif.drv_cb.wdata  <= POISON_DATA;
    vif.drv_cb.wstrb  <= POISON_STRB;
  endtask

  protected task park_ar();
    vif.drv_cb.arvalid <= 1'b0;
    vif.drv_cb.arid    <= POISON_ID;
    vif.drv_cb.araddr  <= POISON_ADDR;
    vif.drv_cb.arlen   <= POISON_LEN;
    vif.drv_cb.arsize  <= POISON_SIZE;
    vif.drv_cb.arburst <= POISON_BURST;
  endtask

endclass
