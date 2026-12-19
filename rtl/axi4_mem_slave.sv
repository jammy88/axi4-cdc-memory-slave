// AXI4 memory slave: 16 KB SRAM behind independent write and read channels.
// 32-bit data, 16-bit byte address, 4-bit ID, 4 bytes per beat (AxSIZE = 2), up to 16 beats.
// LOCK, CACHE, PROT, QOS, REGION and USER signals are not implemented.
module axi4_mem_slave (
  input  logic        clk,
  input  logic        rst_n,          // active-low reset
  // AW channel
  input  logic [3:0]  awid,
  input  logic [15:0] awaddr,
  input  logic [7:0]  awlen,
  input  logic [2:0]  awsize,
  input  logic [1:0]  awburst,
  input  logic        awvalid,
  output logic        awready,
  // W channel
  input  logic [31:0] wdata,
  input  logic [3:0]  wstrb,
  input  logic        wlast,
  input  logic        wvalid,
  output logic        wready,
  // B channel
  output logic [3:0]  bid,
  output logic [1:0]  bresp,
  output logic        bvalid,
  input  logic        bready,
  // AR channel
  input  logic [3:0]  arid,
  input  logic [15:0] araddr,
  input  logic [7:0]  arlen,
  input  logic [2:0]  arsize,
  input  logic [1:0]  arburst,
  input  logic        arvalid,
  output logic        arready,
  // R channel
  output logic [3:0]  rid,
  output logic [31:0] rdata,
  output logic [1:0]  rresp,
  output logic        rlast,
  output logic        rvalid,
  input  logic        rready
);

  // SRAM write port (driven by the write path)
  logic        sram_wr_en;
  logic [11:0] sram_wr_addr;
  logic [31:0] sram_wr_data;
  logic [3:0]  sram_wr_strb;
  // SRAM read port (driven by the read path)
  logic        sram_rd_en;
  logic [11:0] sram_rd_addr;
  logic [31:0] sram_rd_data;

  axi4_slave_wr u_wr (
    .clk, .rst_n,
    .awid, .awaddr, .awlen, .awsize, .awburst, .awvalid, .awready,
    .wdata, .wstrb, .wlast, .wvalid, .wready,
    .bid, .bresp, .bvalid, .bready,
    .sram_wr_en, .sram_wr_addr, .sram_wr_data, .sram_wr_strb
  );

  axi4_slave_rd u_rd (
    .clk, .rst_n,
    .arid, .araddr, .arlen, .arsize, .arburst, .arvalid, .arready,
    .rid, .rdata, .rresp, .rlast, .rvalid, .rready,
    .sram_rd_en, .sram_rd_addr, .sram_rd_data
  );

  sram_1r1w #(.ADDR_W(12), .DATA_W(32)) u_sram (
    .clk,
    .wr_en   (sram_wr_en),
    .wr_addr (sram_wr_addr),
    .wr_data (sram_wr_data),
    .wr_strb (sram_wr_strb),
    .rd_en   (sram_rd_en),
    .rd_addr (sram_rd_addr),
    .rd_data (sram_rd_data)
  );

endmodule
