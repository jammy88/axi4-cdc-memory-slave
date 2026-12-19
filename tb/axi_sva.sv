// AXI4 protocol assertions for the memory slave. Passive: only observes the DUT ports.
// Attached to the DUT with bind (bottom of file), so the RTL files stay untouched.
module axi_sva
  import axi_pkg::*;
#(
  parameter string NAME        = "slave",  // label for the hit report
  parameter bit    CHECK_WLAST = 1'b1      // 0 where W may arrive before AW (bridge side)
) (
  input logic        clk,
  input logic        rst_n,
  // AW channel
  input logic [3:0]  awid,
  input logic [15:0] awaddr,
  input logic [7:0]  awlen,
  input logic [2:0]  awsize,
  input logic [1:0]  awburst,
  input logic        awvalid,
  input logic        awready,
  // W channel
  input logic [31:0] wdata,
  input logic [3:0]  wstrb,
  input logic        wlast,
  input logic        wvalid,
  input logic        wready,
  // B channel
  input logic [3:0]  bid,
  input logic [1:0]  bresp,
  input logic        bvalid,
  input logic        bready,
  // AR channel
  input logic [3:0]  arid,
  input logic [15:0] araddr,
  input logic [7:0]  arlen,
  input logic [2:0]  arsize,
  input logic [1:0]  arburst,
  input logic        arvalid,
  input logic        arready,
  // R channel
  input logic [3:0]  rid,
  input logic [31:0] rdata,
  input logic [1:0]  rresp,
  input logic        rlast,
  input logic        rvalid,
  input logic        rready
);

  default clocking cb @(posedge clk); endclocking
  default disable iff (!rst_n);

  // Number of assertion failures, so tb_top can include them in its final verdict
  int unsigned n_fail = 0;

  function automatic void fail(string msg);
    n_fail++;
    $error("SVA: %s", msg);
  endfunction

  // ---------------------------------------------------------------------------
  // Helper state: remembers the request of the transaction in flight
  // ---------------------------------------------------------------------------
  wire aw_hs = awvalid && awready;
  wire w_hs  = wvalid  && wready;
  wire b_hs  = bvalid  && bready;
  wire ar_hs = arvalid && arready;
  wire r_hs  = rvalid  && rready;

  logic [3:0]  aw_id_q;
  logic [3:0]  ar_id_q;
  logic [7:0]  aw_len_q;
  logic [7:0]  ar_len_q;
  // beats seen so far in the current burst
  logic [7:0]  w_cnt;
  logic [7:0]  r_cnt;
  logic        b_pending;                // WLAST accepted, B not yet accepted
  // INCR request that crosses a 4KB boundary
  logic        aw_cross_q;
  logic        ar_cross_q;

  // Address of the last byte of an INCR burst: addr + len * 4 + 3 (17 bits, no overflow)
  wire [16:0] aw_last_byte = {1'b0, awaddr} + {7'b0, awlen, 2'b11};
  wire [16:0] ar_last_byte = {1'b0, araddr} + {7'b0, arlen, 2'b11};

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      w_cnt     <= '0;
      r_cnt     <= '0;
      b_pending <= 1'b0;
    end else begin
      if (aw_hs) begin
        aw_id_q    <= awid;
        aw_len_q   <= awlen;
        aw_cross_q <= (awburst == BURST_INCR) && (aw_last_byte[16:12] != {1'b0, awaddr[15:12]});
      end
      if (ar_hs) begin
        ar_id_q    <= arid;
        ar_len_q   <= arlen;
        ar_cross_q <= (arburst == BURST_INCR) && (ar_last_byte[16:12] != {1'b0, araddr[15:12]});
      end
      if (w_hs) w_cnt <= wlast ? 8'd0 : w_cnt + 8'd1;
      if (r_hs) r_cnt <= rlast ? 8'd0 : r_cnt + 8'd1;
      if (w_hs && wlast) b_pending <= 1'b1;
      else if (b_hs)     b_pending <= 1'b0;
    end
  end

  // ---------------------------------------------------------------------------
  // 1-5: once VALID is up it stays up, with a stable payload, until READY
  // ---------------------------------------------------------------------------
  a_aw_stable: assert property (
    awvalid && !awready |=> awvalid && $stable({awid, awaddr, awlen, awsize, awburst})
  ) else fail("AW changed or VALID dropped before AWREADY");

  a_w_stable: assert property (
    wvalid && !wready |=> wvalid && $stable({wdata, wstrb, wlast})
  ) else fail("W changed or VALID dropped before WREADY");

  a_ar_stable: assert property (
    arvalid && !arready |=> arvalid && $stable({arid, araddr, arlen, arsize, arburst})
  ) else fail("AR changed or VALID dropped before ARREADY");

  a_r_stable: assert property (
    rvalid && !rready |=> rvalid && $stable({rid, rdata, rresp, rlast})
  ) else fail("R changed or VALID dropped before RREADY");

  a_b_stable: assert property (
    bvalid && !bready |=> bvalid && $stable({bid, bresp})
  ) else fail("B changed or VALID dropped before BREADY");

  // ---------------------------------------------------------------------------
  // 6-7: LAST marks exactly the final beat
  // ---------------------------------------------------------------------------
  if (CHECK_WLAST) begin : g_wlast
    a_wlast_pos: assert property (
      w_hs |-> (wlast == (w_cnt == aw_len_q))
    ) else fail("WLAST is not on beat AWLEN+1");
  end

  a_rlast_pos: assert property (
    r_hs |-> (rlast == (r_cnt == ar_len_q))
  ) else fail("RLAST is not on beat ARLEN+1");

  // ---------------------------------------------------------------------------
  // 8: a write response only follows the last W beat
  // ---------------------------------------------------------------------------
  a_b_after_wlast: assert property (
    bvalid |-> b_pending
  ) else fail("BVALID without a completed W burst");

  // ---------------------------------------------------------------------------
  // 9: IDs are echoed
  // ---------------------------------------------------------------------------
  a_bid_echo: assert property (
    bvalid |-> (bid == aw_id_q)
  ) else fail("BID differs from AWID");

  a_rid_echo: assert property (
    rvalid |-> (rid == ar_id_q)
  ) else fail("RID differs from ARID");

  // ---------------------------------------------------------------------------
  // 10: an INCR burst crossing a 4KB boundary must get SLVERR
  // ---------------------------------------------------------------------------
  a_cross_4kb_wr: assert property (
    bvalid && aw_cross_q |-> (bresp == RESP_SLVERR)
  ) else fail("4KB-crossing write did not get SLVERR");

  a_cross_4kb_rd: assert property (
    rvalid && ar_cross_q |-> (rresp == RESP_SLVERR)
  ) else fail("4KB-crossing read did not get SLVERR");

  // ---------------------------------------------------------------------------
  // 11: no VALID from the slave during reset (not disabled by reset on purpose)
  // ---------------------------------------------------------------------------
  a_reset_valids: assert property (
    @(posedge clk) disable iff (1'b0)
    (!rst_n && $past(!rst_n)) |-> (!bvalid && !rvalid)
  ) else fail("slave VALID high during reset");

  // ---------------------------------------------------------------------------
  // How often each rule's condition really held (a rule that never triggers proves nothing)
  // ---------------------------------------------------------------------------
  int unsigned hit_aw_stall;
  int unsigned hit_w_stall;
  int unsigned hit_ar_stall;
  int unsigned hit_r_stall;
  int unsigned hit_b_stall;
  int unsigned hit_w_beat;
  int unsigned hit_r_beat;
  int unsigned hit_bvalid;
  int unsigned hit_rvalid;
  int unsigned hit_cross_wr;
  int unsigned hit_cross_rd;
  int unsigned hit_reset;
  logic        rst_prev;
  logic        counting;   // 0 until the first clock edge, which clears the counters

  always_ff @(posedge clk) begin
    rst_prev <= rst_n;
    counting <= 1'b1;
    if (counting !== 1'b1) begin
      hit_aw_stall <= 0;  hit_w_stall <= 0;  hit_ar_stall <= 0;  hit_r_stall <= 0;  hit_b_stall <= 0;
      hit_w_beat   <= 0;  hit_r_beat  <= 0;  hit_bvalid   <= 0;  hit_rvalid  <= 0;
      hit_cross_wr <= 0;  hit_cross_rd <= 0; hit_reset    <= 0;
    end else begin
      if (!rst_n && !rst_prev) hit_reset <= hit_reset + 1;
      if (rst_n) begin
        if (awvalid && !awready)  hit_aw_stall <= hit_aw_stall + 1;
        if (wvalid  && !wready)   hit_w_stall  <= hit_w_stall + 1;
        if (arvalid && !arready)  hit_ar_stall <= hit_ar_stall + 1;
        if (rvalid  && !rready)   hit_r_stall  <= hit_r_stall + 1;
        if (bvalid  && !bready)   hit_b_stall  <= hit_b_stall + 1;
        if (w_hs)                 hit_w_beat   <= hit_w_beat + 1;
        if (r_hs)                 hit_r_beat   <= hit_r_beat + 1;
        if (bvalid)               hit_bvalid   <= hit_bvalid + 1;
        if (rvalid)               hit_rvalid   <= hit_rvalid + 1;
        if (bvalid && aw_cross_q) hit_cross_wr <= hit_cross_wr + 1;
        if (rvalid && ar_cross_q) hit_cross_rd <= hit_cross_rd + 1;
      end
    end
  end

  final begin
    $display("SVA hits, %s: stall AW %0d W %0d AR %0d R %0d B %0d | W beats %0d R beats %0d",
             NAME, hit_aw_stall, hit_w_stall, hit_ar_stall, hit_r_stall, hit_b_stall, hit_w_beat, hit_r_beat);
    $display("    BVALID %0d RVALID %0d | 4KB-cross cycles write %0d read %0d | in reset %0d",
             hit_bvalid, hit_rvalid, hit_cross_wr, hit_cross_rd, hit_reset);
  end

endmodule

// Attach to every axi4_mem_slave; .* connects the ports by name
bind axi4_mem_slave axi_sva #(.NAME("slave (mem_clk)")) u_sva (.*);
