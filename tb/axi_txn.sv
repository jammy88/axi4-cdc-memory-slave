// Why a request is illegal (ERR_NONE = legal). Listed in the order the checks are applied.
typedef enum int {
  ERR_NONE, ERR_SIZE, ERR_LEN, ERR_BURST, ERR_ALIGN, ERR_WRAP_LEN, ERR_4KB, ERR_RANGE
} err_kind_e;

// One AXI transaction (read or write): request, data, response and BFM timing knobs.
class axi_txn;

  // Request
  rand bit          is_write;
  rand logic [3:0]  id;
  rand logic [15:0] addr;
  rand logic [7:0]  len;                 // number of beats - 1
  rand logic [2:0]  size;                // bytes per beat = 2**size
  rand logic [1:0]  burst;

  // One entry per beat. Write: data to send. Read: data received.
  rand logic [31:0] data[];
  rand logic [3:0]  strb[];              // write only

  // Response, filled in by the BFM and the monitor
  logic [3:0]       resp_id;             // BID or RID
  logic [1:0]       resp;                // BRESP, or RRESP of the first beat

  // BFM timing knobs
  rand int unsigned addr_delay;      // idle cycles before AWVALID / ARVALID
  rand int unsigned w_gap;           // idle cycles between W beats
  rand int unsigned resp_delay;      // cycles READY stays low after BVALID / RVALID
  rand bit          w_early;         // start W together with AW
  rand bit          r_ready_early;   // keep RREADY high for the whole read

  // Random-test controls
  rand err_kind_e   err_want;        // which kind of illegal request to build (ERR_NONE = legal)
  rand bit          near_zero;       // keep the address in the first 1KB so reads hit written data
  bit               legal_only = 0;  // 1: never build an illegal request

  // Set by the monitor: a read and a write were in flight at the same time
  bit               overlapped = 0;

  constraint c_beats  { data.size() == len + 1; strb.size() == len + 1; }
  constraint c_timing {
    addr_delay inside {[0:3]};
    w_gap      inside {[0:3]};
    resp_delay inside {[0:3]};
  }

  // About 85% legal; the other 15% is split evenly over the seven illegal kinds
  constraint c_err_mix {
    legal_only -> err_want == ERR_NONE;
    err_want dist { ERR_NONE := 85, [ERR_SIZE:ERR_RANGE] :/ 15 };
  }

  // Each field is legal unless err_want asks for exactly that error
  constraint c_size  { (err_want == ERR_SIZE)  ? size != 3'd2        : size == 3'd2; }
  constraint c_len   { (err_want == ERR_LEN)   ? len inside {[16:31]} : len <= 15; }
  constraint c_burst { (err_want == ERR_BURST) ? burst == 2'b11      : burst != 2'b11; }
  constraint c_align { (err_want == ERR_ALIGN) ? addr[1:0] != 2'b00  : addr[1:0] == 2'b00; }
  constraint c_wrap  {
    (err_want == ERR_WRAP_LEN) -> (burst == 2'b10 && !(len inside {1, 3, 7, 15}));
    (err_want != ERR_WRAP_LEN && burst == 2'b10) -> len inside {1, 3, 7, 15};
  }

  // Address: inside the 16KB memory, an INCR burst stays in its 4KB block
  constraint c_range {
    (err_want == ERR_RANGE) -> (addr >= 16'h4000 && addr <= 16'hF000);
    (err_want != ERR_RANGE) -> addr <= 16'h3FFF;
  }
  constraint c_4kb {
    (err_want == ERR_4KB) ->
      (burst == 2'b01 && addr < 16'h3000 && (addr % 4096) + 4 * len + 3 > 4095);
    (err_want != ERR_4KB && burst == 2'b01) -> (addr % 4096) + 4 * len + 3 <= 4095;
  }

  constraint c_hot {
    near_zero dist { 1 := 70, 0 := 30 };
    near_zero -> addr <= 16'h03FF;
  }

  // Byte strobes: mostly full, sometimes none, sometimes a partial pattern
  constraint c_strb {
    foreach (strb[i]) strb[i] dist { 4'hF := 50, 4'h0 := 10, [4'h1:4'hE] :/ 40 };
  }

  // Defaults: one-beat INCR transfer, no delays
  function new();
    is_write = 0;  id = '0;  addr = '0;  len = '0;  size = 3'd2;  burst = 2'b01;
    resp_id = '0;  resp = '0;
    addr_delay = 0;  w_gap = 0;  resp_delay = 0;
    w_early = 0;  r_ready_early = 0;
    err_want = ERR_NONE;
    data = new[1];
    strb = new[1];
  endfunction

  // Set the request fields and size the data arrays to len + 1 beats
  function void setup(bit is_write, logic [3:0] id, logic [15:0] addr,
                      logic [7:0] len, logic [1:0] burst);
    this.is_write = is_write;
    this.id       = id;
    this.addr     = addr;
    this.len      = len;
    this.burst    = burst;
    this.size     = 3'd2;
    data = new[len + 1];
    strb = new[len + 1];
  endfunction

  // Beat i carries base + i; every beat uses the same strobe
  function void fill_data(logic [31:0] base, logic [3:0] strb_value);
    foreach (data[i]) begin
      data[i] = base + i;
      strb[i] = strb_value;
    end
  endfunction

  // Empty string if both transactions match, otherwise the first difference
  function string diff(axi_txn other);
    if (is_write !== other.is_write) return "direction differs";
    if (id !== other.id)             return $sformatf("id %h vs %h", id, other.id);
    if (addr !== other.addr)         return $sformatf("addr %h vs %h", addr, other.addr);
    if (len !== other.len)           return $sformatf("len %0d vs %0d", len, other.len);
    if (size !== other.size)         return $sformatf("size %0d vs %0d", size, other.size);
    if (burst !== other.burst)       return $sformatf("burst %0d vs %0d", burst, other.burst);
    if (resp_id !== other.resp_id)   return $sformatf("resp_id %h vs %h", resp_id, other.resp_id);
    if (resp !== other.resp)         return $sformatf("resp %b vs %b", resp, other.resp);
    if (data.size() != other.data.size())
      return $sformatf("beats %0d vs %0d", data.size(), other.data.size());
    foreach (data[i]) begin
      if (data[i] !== other.data[i])
        return $sformatf("beat %0d data %h vs %h", i, data[i], other.data[i]);
      if (is_write && strb[i] !== other.strb[i])
        return $sformatf("beat %0d strb %b vs %b", i, strb[i], other.strb[i]);
    end
    return "";
  endfunction

  function string convert2string();
    return $sformatf("%s id=%h addr=%h len=%0d size=%0d burst=%0d resp=%b",
                     is_write ? "WR" : "RD", id, addr, len, size, burst, resp);
  endfunction

endclass
