# Verification Test Plan: AXI4 Memory Slave with CDC Bridge

## 1. Scope

**Design under test:** `axi4_mem_slave_cdc`. An AXI4 slave port on `clk` (ACLK), connected through an
async-FIFO clock-domain-crossing bridge (one FIFO per channel: AW, W, AR, B, R) to an AXI4 memory
slave and a 16 KB SRAM on `mem_clk`. Each clock domain has its own reset synchronizer.

**Environment:** class-based SystemVerilog testbench. A BFM drives the AXI master side, a passive
monitor rebuilds each transaction, and a scoreboard checks it against an independent reference
model. Functional coverage is sampled per transaction. SVA checkers are attached with `bind` on
both sides of the bridge and on every async FIFO.

**Stimulus:** directed tests T1–T11 plus constrained-random traffic (1,000 transactions one at a
time and 100 concurrent write/read pairs per run, with about 15% deliberately illegal requests).

## 2. Features and how each is verified

| ID | Feature | Stimulus | Checker | Coverage |
|---|---|---|---|---|
| F1 | INCR burst write and read, 1–16 beats | T1, T8 | Scoreboard (reference memory) | `cx_dir_burst_len` |
| F2 | WRAP burst wraps at the container boundary (2, 4, 8, 16 beats) | T8 | Scoreboard (independent next-address model) | `cx_wrap` (length × start position) |
| F3 | FIXED burst keeps one address | T8 | Scoreboard | `cp_burst` |
| F4 | Byte strobes update only enabled lanes | T2, T8 | Scoreboard (per-lane reference update) | `cg_strb` (full, none, single lane, other) |
| F5 | BID and RID echo the request ID | All | Scoreboard, `a_bid_echo`, `a_rid_echo` | `cp_id` |
| F6 | WLAST and RLAST on the last beat | All | `a_wlast_pos`, `a_rlast_pos`, scoreboard beat count | `cp_len` |
| F7 | Illegal requests (size, length, reserved burst, alignment, WRAP length, 4 KB crossing, address range) return SLVERR, leave memory unchanged, and still complete all beats | T3, T10, T8 | Scoreboard (error classification, memory check) | `cp_err`, `cx_resp_err`, `cx_err_dir` |
| F8 | No burst crosses a 4 KB boundary unflagged | T8, T10 | `a_cross_4kb_wr`, `a_cross_4kb_rd`, scoreboard | `cp_err` (4 KB bin) |
| F9 | First and last word of memory | T7 | Scoreboard | `cp_edge` |
| F10 | VALID stays high and payload stays stable until READY | All | `a_aw_stable`, `a_w_stable`, `a_ar_stable`, `a_r_stable`, `a_b_stable` | – |
| F11 | Write response only after the last write beat | All | `a_b_after_wlast` | – |
| F12 | Slave VALID outputs low during reset | Reset | `a_reset_valids` | – |
| F13 | Read and write in flight at the same time | T6, T9 | Scoreboard | `cp_overlap` |
| F14 | Master timing variation (address delay, response delay, W with AW, RREADY early) | T4, T5, T8 | Scoreboard | `cg_timing` |
| F15 | Gray-coded FIFO pointers change one bit per clock | All | `a_wr_gray_one_bit`, `a_rd_gray_one_bit` | – |
| F16 | Async FIFO never overflows or underflows; full and empty flags never miss a real full or empty | All, `tb_async_fifo` | `a_no_overflow`, `a_no_underflow`, `a_full_flag`, `a_empty_flag`, unit test | FIFO full and empty hit counts |
| F17 | Correct data at clock ratios from 4:1 to 1:4, including non-integer ratios | Regression | All checkers above | 7 `mem_clk` periods |
| F18 | Per-domain reset synchronizers (async assert, sync deassert) | All, `tb_async_fifo` | Scoreboard, FIFO checks after reset | – |
| F19 | Latency and throughput | T11 | Measured and reported per run | – |

## 3. Regression

`sim/regress.py` runs `tb_top` once per seed, cycling through `mem_clk` periods of 2.5, 5, 7, 10, 13,
20 and 40 ns (`clk` is 10 ns). Each run records its coverage samples. Coverage is then merged across
all runs by replaying the recorded samples into the coverage model, and a report lists every run
with a rerun command for any failure.

## 4. Sign-off criteria and results

| Criterion | Target | Result |
|---|---|---|
| Regression runs | All pass | 21 of 21 (7 clock ratios, 3 seeds each) |
| Random transactions | – | 25,977 (186,443 scoreboard checks) |
| Assertion failures | 0 | 0 (19 assertions) |
| Merged functional coverage | 100% | 100% |
| Lint (Verilator `-Wall`) | Clean | Clean |

## 5. Measured performance (`clk` 10 ns, 16-beat bursts)

| `mem_clk` | Read latency (AR to first RVALID) | Read throughput | Write throughput |
|---|---|---|---|
| 2.5 ns | 5 cycles | 1.00 beat/cycle | 1.00 beat/cycle |
| 10 ns | 9 cycles | 0.52 beat/cycle | 1.00 beat/cycle |
| 40 ns | 25 cycles | 0.13 beat/cycle | 0.32 beat/cycle |
