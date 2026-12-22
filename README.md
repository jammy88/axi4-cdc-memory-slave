# AXI4 Memory Slave with CDC Bridge

An AMBA AXI4 memory slave in SystemVerilog, with an async-FIFO clock-domain-crossing bridge
between the AXI clock and the memory clock, verified by a class-based, self-checking
SystemVerilog testbench with SVA, functional coverage and a Python multi-seed regression.

## Results

| | |
|---|---|
| Regression | 21 seeds spread over 7 clock ratios (`mem_clk` : `clk` from 4:1 to 1:4, 3 seeds each), all passing |
| Stimulus | 25,977 constrained-random transactions, 186,443 scoreboard checks |
| Assertions | 19 SVA properties, 0 failures |
| Functional coverage | 100% merged across seeds |
| Lint | Verilator `-Wall` clean |

## Design

```
            clk domain (ACLK)                     mem_clk domain
          ┌────────────────────────────────────────────────────────────────┐
          │                axi4_mem_slave_cdc                              │
 AXI4  AW ─▶ async FIFO ─────────────────▶ ┐                               │
 master W ─▶ async FIFO ─────────────────▶ │   axi4_mem_slave              │
       AR ─▶ async FIFO ─────────────────▶ │   write FSM, read FSM,  ──▶ SRAM 16 KB
       B  ◀─ async FIFO ◀───────────────── │   request checker,            │
       R  ◀─ async FIFO ◀───────────────── ┘   burst address generator     │
          │  reset_sync (clk)                  reset_sync (mem_clk)        │
          └────────────────────────────────────────────────────────────────┘
```

**AXI4 slave (`rtl/axi4_mem_slave.sv`)**
- INCR, WRAP and FIXED bursts of 1–16 beats, 32-bit data, per-byte write strobes
- ID echo on B and R, OKAY and SLVERR responses
- Illegal requests (unsupported size, length over 16, reserved burst, unaligned address, illegal
  WRAP length, 4 KB boundary crossing, out-of-range address) return SLVERR, leave memory
  unchanged and still complete every beat
- Separate write FSM (IDLE, DATA, RESP) and read FSM (IDLE, FETCH, DATA)
- 4096 × 32-bit synchronous SRAM with one-cycle read latency

**CDC bridge (`rtl/axi4_mem_slave_cdc.sv`)**
- One asynchronous FIFO per AXI channel, depth 8, first-word fall-through so FIFO status maps
  directly onto VALID and READY
- Gray-coded read and write pointers crossing through two-flop synchronizers
- Registered, conservative full and empty flags
- Reset synchronizer per domain: asynchronous assert, synchronous deassert
- The original slave is reused unchanged in the `mem_clk` domain

## Verification

```
tb_top ── BFM ──▶ AXI interface ──▶ DUT
            │           │
   timing coverage   monitor ──▶ mailbox ──▶ scoreboard ──▶ functional coverage
                                            (reference model)
          SVA bound to: bridge AXI side, slave AXI side, every async FIFO
```

- **BFM and monitor** with clocking blocks; the monitor rebuilds each transaction from handshakes
  on all channels independently (W may be accepted before AW)
- **Scoreboard** with an independent reference model: its own next-address and legality rules,
  per-byte reference memory, and checks of data, response, ID and beat count
- **Constrained-random transactions**: weighted error injection (about 15% illegal), WRAP and
  4 KB constraints, address hot spots, strobe patterns and master timing variation
- **SVA**: handshake stability, WLAST and RLAST position, B after the last W, ID echo, 4 KB
  boundary, reset behavior, gray pointers changing one bit per clock, FIFO overflow and underflow,
  full and empty flag correctness
- **Functional coverage**: direction × burst × length, response × error kind, WRAP length ×
  start position, memory edges, concurrent read and write, byte strobes, master timing
- **Directed tests** T1–T11, including all illegal request kinds and memory edges
- **Regression** (`sim/regress.py`): one seed per run, cycling through seven `mem_clk` periods;
  coverage is merged across runs by replaying the recorded samples into the coverage model; a
  report lists every run and a rerun command for any failure

See [`docs/test_plan.md`](docs/test_plan.md) for the feature-by-feature verification plan.

## Performance

16-beat bursts, `clk` = 10 ns, master with no added delays (test T11):

| `mem_clk` | Read latency (AR to first RVALID) | Read throughput | Write throughput |
|---|---|---|---|
| 2.5 ns | 5 cycles | 1.00 beat/cycle | 1.00 beat/cycle |
| 5 ns | 6 cycles | 1.00 beat/cycle | 1.00 beat/cycle |
| 10 ns | 9 cycles | 0.52 beat/cycle | 1.00 beat/cycle |
| 20 ns | 15 cycles | 0.26 beat/cycle | 0.57 beat/cycle |
| 40 ns | 25 cycles | 0.13 beat/cycle | 0.32 beat/cycle |

The slave alone returns its first read beat 2 `mem_clk` cycles after AR. The bridge adds
synchronizer latency but not a throughput limit: throughput is set by the slower clock domain
and by the slave's read FSM (one beat every two `mem_clk` cycles).

## Repository layout

```
rtl/   axi_pkg, burst_addr_gen, axi_req_check, sram_1r1w, axi4_slave_wr, axi4_slave_rd,
       axi4_mem_slave, sync_2ff, reset_sync, async_fifo, axi4_mem_slave_cdc
tb/    axi_if, axi_txn, axi_master_bfm, axi_monitor, scoreboard, axi_cov, axi_tb_pkg,
       axi_sva, cdc_sva, tb_top, cov_replay, plus unit testbenches (tb_async_fifo, ...)
sim/   files.f, replay.f, regress.py
docs/  test_plan.md
```

## Running

Full testbench and regression (Cadence Xcelium), from `sim/`:

```
xrun -sv -access +r -coverage functional -covoverwrite -f files.f -top tb_top
xrun -sv -access +r -coverage functional -covoverwrite -f files.f -top tb_top -svseed 7 +MEM_PERIOD=13
python3 regress.py                      # 21 seeds, all seven clock ratios
python3 regress.py --seeds 35 --start 100
```

Plusargs for `tb_top`: `+MEM_PERIOD=<ns>` (default 10), `+LEGAL_ONLY`, `+DUMP` (waveform),
`+COV_RECORD=<file>`.

Lint and unit tests (Verilator and Icarus Verilog), from the repository root:

```
verilator --lint-only -Wall -sv rtl/axi_pkg.sv rtl/burst_addr_gen.sv rtl/axi_req_check.sv \
  rtl/sram_1r1w.sv rtl/axi4_slave_wr.sv rtl/axi4_slave_rd.sv rtl/axi4_mem_slave.sv \
  rtl/sync_2ff.sv rtl/reset_sync.sv rtl/async_fifo.sv rtl/axi4_mem_slave_cdc.sv \
  --top-module axi4_mem_slave_cdc

iverilog -g2012 -o sim/fifo.vvp rtl/sync_2ff.sv rtl/reset_sync.sv rtl/async_fifo.sv tb/tb_async_fifo.sv
vvp -n sim/fifo.vvp
```

## Tools

SystemVerilog, Cadence Xcelium 25.09, Verilator 5, Icarus Verilog, Python 3.
