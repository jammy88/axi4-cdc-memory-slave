// AXI4 memory slave with a clock-domain-crossing bridge.
// The AXI port runs on clk (ACLK); the existing slave and its SRAM run on mem_clk.
// Each of the five AXI channels crosses through its own async FIFO:
//   AW, W, AR : clk -> mem_clk
//   B, R      : mem_clk -> clk
// Each domain gets its own reset synchronizer (async assert, sync deassert).
module axi4_mem_slave_cdc #(
  parameter int FIFO_ADDR_WIDTH = 3        // FIFO depth 8 per channel
) (
  input  logic        clk,                 // AXI clock (ACLK)
  input  logic        mem_clk,             // memory-side clock
  input  logic        rst_n,               // raw asynchronous reset, active low
  // Write address channel
  input  logic [3:0]  awid,
  input  logic [15:0] awaddr,
  input  logic [7:0]  awlen,
  input  logic [2:0]  awsize,
  input  logic [1:0]  awburst,
  input  logic        awvalid,
  output logic        awready,
  // Write data channel
  input  logic [31:0] wdata,
  input  logic [3:0]  wstrb,
  input  logic        wlast,
  input  logic        wvalid,
  output logic        wready,
  // Write response channel
  output logic [3:0]  bid,
  output logic [1:0]  bresp,
  output logic        bvalid,
  input  logic        bready,
  // Read address channel
  input  logic [3:0]  arid,
  input  logic [15:0] araddr,
  input  logic [7:0]  arlen,
  input  logic [2:0]  arsize,
  input  logic [1:0]  arburst,
  input  logic        arvalid,
  output logic        arready,
  // Read data channel
  output logic [3:0]  rid,
  output logic [31:0] rdata,
  output logic [1:0]  rresp,
  output logic        rlast,
  output logic        rvalid,
  input  logic        rready
);

  // Packed widths of each channel's payload
  localparam int AW_WIDTH = 4 + 16 + 8 + 3 + 2;   // id, addr, len, size, burst
  localparam int W_WIDTH  = 32 + 4 + 1;           // data, strb, last
  localparam int B_WIDTH  = 4 + 2;                // id, resp
  localparam int AR_WIDTH = AW_WIDTH;
  localparam int R_WIDTH  = 4 + 32 + 2 + 1;       // id, data, resp, last

  // ---------------- Resets ----------------
  logic aclk_rst_n;                        // reset synchronized to clk
  logic mem_rst_n;                         // reset synchronized to mem_clk

  reset_sync u_rst_aclk (.clk(clk),     .arst_n(rst_n), .rst_n(aclk_rst_n));
  reset_sync u_rst_mem  (.clk(mem_clk), .arst_n(rst_n), .rst_n(mem_rst_n));

  // ---------------- Memory-side AXI signals (mem_clk) ----------------
  // Write address
  logic [3:0]  mem_awid;
  logic [15:0] mem_awaddr;
  logic [7:0]  mem_awlen;
  logic [2:0]  mem_awsize;
  logic [1:0]  mem_awburst;
  logic        mem_awvalid;
  logic        mem_awready;
  // Write data
  logic [31:0] mem_wdata;
  logic [3:0]  mem_wstrb;
  logic        mem_wlast;
  logic        mem_wvalid;
  logic        mem_wready;
  // Write response
  logic [3:0]  mem_bid;
  logic [1:0]  mem_bresp;
  logic        mem_bvalid;
  logic        mem_bready;
  // Read address
  logic [3:0]  mem_arid;
  logic [15:0] mem_araddr;
  logic [7:0]  mem_arlen;
  logic [2:0]  mem_arsize;
  logic [1:0]  mem_arburst;
  logic        mem_arvalid;
  logic        mem_arready;
  // Read data
  logic [3:0]  mem_rid;
  logic [31:0] mem_rdata;
  logic [1:0]  mem_rresp;
  logic        mem_rlast;
  logic        mem_rvalid;
  logic        mem_rready;

  // FIFO status
  logic aw_full;
  logic aw_empty;
  logic w_full;
  logic w_empty;
  logic ar_full;
  logic ar_empty;
  logic b_full;
  logic b_empty;
  logic r_full;
  logic r_empty;

  // ---------------- AW: clk -> mem_clk ----------------
  async_fifo #(.DATA_WIDTH(AW_WIDTH), .ADDR_WIDTH(FIFO_ADDR_WIDTH)) u_aw_fifo (
    .wr_clk   (clk),       .wr_rst_n (aclk_rst_n),
    .wr_en    (awvalid),
    .wr_data  ({awid, awaddr, awlen, awsize, awburst}),
    .wr_full  (aw_full),
    .rd_clk   (mem_clk),   .rd_rst_n (mem_rst_n),
    .rd_en    (mem_awready),
    .rd_data  ({mem_awid, mem_awaddr, mem_awlen, mem_awsize, mem_awburst}),
    .rd_empty (aw_empty)
  );
  assign awready     = !aw_full;
  assign mem_awvalid = !aw_empty;

  // ---------------- W: clk -> mem_clk ----------------
  async_fifo #(.DATA_WIDTH(W_WIDTH), .ADDR_WIDTH(FIFO_ADDR_WIDTH)) u_w_fifo (
    .wr_clk   (clk),       .wr_rst_n (aclk_rst_n),
    .wr_en    (wvalid),
    .wr_data  ({wdata, wstrb, wlast}),
    .wr_full  (w_full),
    .rd_clk   (mem_clk),   .rd_rst_n (mem_rst_n),
    .rd_en    (mem_wready),
    .rd_data  ({mem_wdata, mem_wstrb, mem_wlast}),
    .rd_empty (w_empty)
  );
  assign wready     = !w_full;
  assign mem_wvalid = !w_empty;

  // ---------------- AR: clk -> mem_clk ----------------
  async_fifo #(.DATA_WIDTH(AR_WIDTH), .ADDR_WIDTH(FIFO_ADDR_WIDTH)) u_ar_fifo (
    .wr_clk   (clk),       .wr_rst_n (aclk_rst_n),
    .wr_en    (arvalid),
    .wr_data  ({arid, araddr, arlen, arsize, arburst}),
    .wr_full  (ar_full),
    .rd_clk   (mem_clk),   .rd_rst_n (mem_rst_n),
    .rd_en    (mem_arready),
    .rd_data  ({mem_arid, mem_araddr, mem_arlen, mem_arsize, mem_arburst}),
    .rd_empty (ar_empty)
  );
  assign arready     = !ar_full;
  assign mem_arvalid = !ar_empty;

  // ---------------- B: mem_clk -> clk ----------------
  async_fifo #(.DATA_WIDTH(B_WIDTH), .ADDR_WIDTH(FIFO_ADDR_WIDTH)) u_b_fifo (
    .wr_clk   (mem_clk),   .wr_rst_n (mem_rst_n),
    .wr_en    (mem_bvalid),
    .wr_data  ({mem_bid, mem_bresp}),
    .wr_full  (b_full),
    .rd_clk   (clk),       .rd_rst_n (aclk_rst_n),
    .rd_en    (bready),
    .rd_data  ({bid, bresp}),
    .rd_empty (b_empty)
  );
  assign mem_bready = !b_full;
  assign bvalid     = !b_empty;

  // ---------------- R: mem_clk -> clk ----------------
  async_fifo #(.DATA_WIDTH(R_WIDTH), .ADDR_WIDTH(FIFO_ADDR_WIDTH)) u_r_fifo (
    .wr_clk   (mem_clk),   .wr_rst_n (mem_rst_n),
    .wr_en    (mem_rvalid),
    .wr_data  ({mem_rid, mem_rdata, mem_rresp, mem_rlast}),
    .wr_full  (r_full),
    .rd_clk   (clk),       .rd_rst_n (aclk_rst_n),
    .rd_en    (rready),
    .rd_data  ({rid, rdata, rresp, rlast}),
    .rd_empty (r_empty)
  );
  assign mem_rready = !r_full;
  assign rvalid     = !r_empty;

  // ---------------- Existing slave, unchanged, in the mem_clk domain ----------------
  axi4_mem_slave u_core (
    .clk     (mem_clk),     .rst_n   (mem_rst_n),
    .awid    (mem_awid),    .awaddr  (mem_awaddr), .awlen (mem_awlen),
    .awsize  (mem_awsize),  .awburst (mem_awburst),
    .awvalid (mem_awvalid), .awready (mem_awready),
    .wdata   (mem_wdata),   .wstrb   (mem_wstrb),  .wlast (mem_wlast),
    .wvalid  (mem_wvalid),  .wready  (mem_wready),
    .bid     (mem_bid),     .bresp   (mem_bresp),
    .bvalid  (mem_bvalid),  .bready  (mem_bready),
    .arid    (mem_arid),    .araddr  (mem_araddr), .arlen (mem_arlen),
    .arsize  (mem_arsize),  .arburst (mem_arburst),
    .arvalid (mem_arvalid), .arready (mem_arready),
    .rid     (mem_rid),     .rdata   (mem_rdata),  .rresp (mem_rresp),
    .rlast   (mem_rlast),
    .rvalid  (mem_rvalid),  .rready  (mem_rready)
  );

endmodule
