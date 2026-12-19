// AXI4 write path: AW -> W -> B, one outstanding transaction.
// Illegal requests are consumed completely (all W beats), never written, and answered with SLVERR.
module axi4_slave_wr
  import axi_pkg::*;
(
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
  // SRAM write port
  output logic        sram_wr_en,
  output logic [11:0] sram_wr_addr,
  output logic [31:0] sram_wr_data,
  output logic [3:0]  sram_wr_strb
);

  // ---------------------------------------------------------------------------
  // State register
  // ---------------------------------------------------------------------------
  typedef enum logic [1:0] {W_IDLE, W_DATA, W_RESP} state_t;
  state_t state, next_state;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) state <= W_IDLE;
    else        state <= next_state;
  end

  // ---------------------------------------------------------------------------
  // Handshakes and Moore outputs (depend on the state only)
  // ---------------------------------------------------------------------------
  logic aw_hs;
  logic w_hs;
  logic b_hs;

  assign awready = (state == W_IDLE);
  assign wready  = (state == W_DATA);
  assign bvalid  = (state == W_RESP);

  assign aw_hs = awvalid && awready;
  assign w_hs  = wvalid  && wready;
  assign b_hs  = bvalid  && bready;

  // ---------------------------------------------------------------------------
  // Next-state logic
  // ---------------------------------------------------------------------------
  always_comb begin
    next_state = state;
    case (state)
      W_IDLE:  if (aw_hs)          next_state = W_DATA;
      W_DATA:  if (w_hs && wlast)  next_state = W_RESP;
      W_RESP:  if (b_hs)           next_state = W_IDLE;
      default:                     next_state = W_IDLE;
    endcase
  end

  // ---------------------------------------------------------------------------
  // Request registers: loaded at the AW handshake, address advances per W beat
  // (no reset needed: only used after an AW handshake has loaded them)
  // ---------------------------------------------------------------------------
  logic [3:0]  id_q;
  logic [15:0] addr_q;      // byte address of the current beat
  logic [3:0]  len_q;
  logic [1:0]  burst_q;
  logic [15:0] next_addr;
  logic        aw_legal;    // legality of the request on the AW channel
  logic        legal_q;     // legality of the request being served

  always_ff @(posedge clk) begin
    if (aw_hs) begin
      legal_q <= aw_legal;
      id_q    <= awid;
      addr_q  <= awaddr;
      len_q   <= awlen[3:0];
      burst_q <= awburst;
    end else if (w_hs) begin
      addr_q  <= next_addr;
    end
  end

  axi_req_check u_req_check (
    .addr  (awaddr),
    .len   (awlen),
    .size  (awsize),
    .burst (awburst),
    .legal (aw_legal)
  );

  burst_addr_gen u_burst_addr_gen (
    .addr      (addr_q),
    .len       (len_q),
    .burst     (burst_q),
    .next_addr (next_addr)
  );

  // ---------------------------------------------------------------------------
  // B channel and SRAM write port
  // ---------------------------------------------------------------------------
  assign bid   = id_q;
  assign bresp = legal_q ? RESP_OKAY : RESP_SLVERR;

  assign sram_wr_en   = w_hs && legal_q;   // illegal requests never write the memory
  assign sram_wr_addr = addr_q[13:2];   // byte address -> word address
  assign sram_wr_data = wdata;
  assign sram_wr_strb = wstrb;

endmodule
