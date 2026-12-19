// AXI4 read path: AR -> R (one beat per handshake), one outstanding transaction.
// Illegal requests still return LEN + 1 beats (RDATA = 0, RRESP = SLVERR) and never read the memory.
module axi4_slave_rd
  import axi_pkg::*;
(
  input  logic        clk,
  input  logic        rst_n,          // active-low reset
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
  input  logic        rready,
  // SRAM read port (data returns one cycle after sram_rd_en)
  output logic        sram_rd_en,
  output logic [11:0] sram_rd_addr,
  input  logic [31:0] sram_rd_data
);

  // ---------------------------------------------------------------------------
  // State register
  // ---------------------------------------------------------------------------
  typedef enum logic [1:0] {R_IDLE, R_FETCH, R_DATA} state_t;
  state_t state, next_state;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) state <= R_IDLE;
    else        state <= next_state;
  end

  // ---------------------------------------------------------------------------
  // Handshakes and Moore outputs (depend on the state only)
  // ---------------------------------------------------------------------------
  logic ar_hs;
  logic r_hs;
  logic ar_legal;           // legality of the request on the AR channel
  logic legal_q;            // legality of the request being served (latched at the AR handshake)

  assign arready    = (state == R_IDLE);
  assign sram_rd_en = (state == R_FETCH) && legal_q;   // SRAM data is valid in the next cycle
  assign rvalid     = (state == R_DATA);

  assign ar_hs = arvalid && arready;
  assign r_hs  = rvalid  && rready;

  // ---------------------------------------------------------------------------
  // Next-state logic
  // ---------------------------------------------------------------------------
  always_comb begin
    next_state = state;
    case (state)
      R_IDLE:  if (ar_hs) next_state = R_FETCH;
      R_FETCH:            next_state = R_DATA;
      R_DATA:  if (r_hs) begin
                 if (rlast) next_state = R_IDLE;    // last beat accepted
                 else       next_state = R_FETCH;   // fetch the next beat
               end
      default:            next_state = R_IDLE;
    endcase
  end

  // ---------------------------------------------------------------------------
  // Request registers: loaded at the AR handshake, address and beat counter
  // advance per accepted R beat
  // (no reset needed: only used after an AR handshake has loaded them)
  // ---------------------------------------------------------------------------
  logic [3:0]  id_q;
  logic [15:0] addr_q;      // byte address of the current beat
  logic [7:0]  len_q;       // 8 bits: an illegal request may ask for up to 256 beats
  logic [1:0]  burst_q;
  logic [7:0]  cnt_q;       // index of the current beat, 0 .. len_q
  logic [15:0] next_addr;

  always_ff @(posedge clk) begin
    if (ar_hs) begin
      legal_q <= ar_legal;
      id_q    <= arid;
      addr_q  <= araddr;
      len_q   <= arlen;
      burst_q <= arburst;
      cnt_q   <= '0;
    end else if (r_hs) begin
      addr_q  <= next_addr;
      cnt_q   <= cnt_q + 8'd1;
    end
  end

  axi_req_check u_req_check (
    .addr  (araddr),
    .len   (arlen),
    .size  (arsize),
    .burst (arburst),
    .legal (ar_legal)
  );

  // Only legal bursts (len <= 15) need the next address
  burst_addr_gen u_burst_addr_gen (
    .addr      (addr_q),
    .len       (len_q[3:0]),
    .burst     (burst_q),
    .next_addr (next_addr)
  );

  // ---------------------------------------------------------------------------
  // R channel and SRAM read port
  // ---------------------------------------------------------------------------
  assign rid   = id_q;
  assign rdata = legal_q ? sram_rd_data : 32'd0;   // SRAM output is held: rd_en is only high in R_FETCH
  assign rresp = legal_q ? RESP_OKAY : RESP_SLVERR;
  assign rlast = (cnt_q == len_q);      // last beat of the burst

  assign sram_rd_addr = addr_q[13:2];   // byte address -> word address

endmodule
