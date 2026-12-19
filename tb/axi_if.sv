// AXI4 bus interface: all channel signals plus the clocking blocks used by the testbench.
interface axi_if (
  input logic clk,
  input logic rst_n
);

  // Master-driven signals start at 0 so the bus is quiet (no X) before the first transfer.

  // AW channel
  logic [3:0]  awid     = '0;
  logic [15:0] awaddr   = '0;
  logic [7:0]  awlen    = '0;
  logic [2:0]  awsize   = '0;
  logic [1:0]  awburst  = '0;
  logic        awvalid  = 1'b0;
  logic        awready;
  // W channel
  logic [31:0] wdata    = '0;
  logic [3:0]  wstrb    = '0;
  logic        wlast    = 1'b0;
  logic        wvalid   = 1'b0;
  logic        wready;
  // B channel
  logic [3:0]  bid;
  logic [1:0]  bresp;
  logic        bvalid;
  logic        bready   = 1'b0;
  // AR channel
  logic [3:0]  arid     = '0;
  logic [15:0] araddr   = '0;
  logic [7:0]  arlen    = '0;
  logic [2:0]  arsize   = '0;
  logic [1:0]  arburst  = '0;
  logic        arvalid  = 1'b0;
  logic        arready;
  // R channel
  logic [3:0]  rid;
  logic [31:0] rdata;
  logic [1:0]  rresp;
  logic        rlast;
  logic        rvalid;
  logic        rready   = 1'b0;

  // Driver view (testbench side): inputs are sampled just before the clock edge,
  // outputs change 1 time unit after it, so the DUT never races with the testbench.
  clocking drv_cb @(posedge clk);
    default input #1step output #1;
    output awid, awaddr, awlen, awsize, awburst, awvalid;
    input  awready;
    output wdata, wstrb, wlast, wvalid;
    input  wready;
    input  bid, bresp, bvalid;
    output bready;
    output arid, araddr, arlen, arsize, arburst, arvalid;
    input  arready;
    input  rid, rdata, rresp, rlast, rvalid;
    output rready;
  endclocking

  // Monitor view: samples every signal, drives none
  clocking mon_cb @(posedge clk);
    default input #1step;
    input awid, awaddr, awlen, awsize, awburst, awvalid, awready;
    input wdata, wstrb, wlast, wvalid, wready;
    input bid, bresp, bvalid, bready;
    input arid, araddr, arlen, arsize, arburst, arvalid, arready;
    input rid, rdata, rresp, rlast, rvalid, rready;
  endclocking

endinterface
