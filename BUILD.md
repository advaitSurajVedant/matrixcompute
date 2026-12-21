# Software, hardware interface and build

[Run a layer](#running-a-linear-layer) · [Registers](#submit-one-job) · [Buffers](#host-buffers) · [Tests](#verification-and-synthesis) · [AWS F2](#aws-f2) · [File map](#source-file-map)

## Running a linear layer

The application sends **one command per matrix product** with `A[M,K] × B[K,N] → C[M,N]`. The FPGA walks every tile. The CPU never sends individual multiply instructions.

| Software layer | What it owns |
| --- | --- |
| Inference application | Quantize M token rows of width K and N weight vectors. Transpose weights from `[N,K]` to `[K,N]` before packing. Apply scales, bias and activation after the product. |
| [host/matrix.py](host/matrix.py) | Validate signed inputs, pad and pack bytes, program registers, poll status and crop C to a flat row-major list. |
| Platform adapter, e.g. [fpga/aws/demo.py](fpga/aws/demo.py) | Map DMA buffers, copy data, handle coherency and provide ordered `read32(offset)` and `write32(offset, value)` callbacks. |
| [host/golden.py](host/golden.py) | Independently compute the expected rows for verification. It can run without a card. |

```mermaid
sequenceDiagram
    participant App as Application
    participant Host as host/matrix.py
    participant Mem as DMA buffers
    participant FPGA as matrix_processor.sv
    App->>Host: prepare(A, B) and buffer_sizes
    Host-->>App: Packed bytes and padded lengths
    App->>Mem: Map A, B, C and publish inputs
    App->>Host: submit with device addresses, M, N, K and flags
    Host->>FPGA: Check STATUS and FORMAT, write settings, START
    App->>Host: wait
    FPGA->>Mem: Read A and B, write C as tiles finish
    FPGA->>Mem: Read back the last 64 bytes
    FPGA-->>Host: DONE observed by polling
    Host-->>App: Success
    App->>Mem: Synchronize and read C
    App->>Host: unpack_output
    Host-->>App: M times N signed values
```

**Try it without hardware** from the repository root. `make host` runs these examples and the Python unit tests. `make demo` runs the same numbers through RTL.

```pycon
>>> from host import matrix, golden
>>> a = [[1, -2, 3], [4, -5, 6]]
>>> b = [[1, -2], [3, 4], [5, -6]]
>>> job = matrix.prepare(a, b)
>>> sizes = matrix.buffer_sizes(job.m, job.n, job.k, wide=True)
>>> sizes
(256, 128, 1024)
>>> golden.matmul(a, b, core="exact", wide=True)
[[10, -28], [19, -64]]

```

Use `wide=True` for INT32 throughout sizing, submission, unpacking and checking. The host helpers default to packed output while the reference defaults to INT32. With zero-centered quantization and one scale per input, multiply wide results by `scale_a * scale_b` to recover real units. For per-channel weights use `scale_b[j]` for column j.

**Reuse across calls.** Pack and map constant weights once. The hardware still fetches B on each job. A packed C can serve as the next A after DONE when dimensions, scale and element width match and no intermediate operation is needed. Alternate two disjoint buffers for successive outputs.

## Choose a build

[Top level](rtl/processor/matrix_processor.sv) uses one rising-edge clock and active-high synchronous reset. The 32-bit AXI4-Lite slave accepts commands. The AXI4 master uses 64-bit byte addresses, 512-bit data, a distinct ID per active read, write ID zero and 1–4 beat INCR bursts. The [DMA engines](docs/diagrams/dma.svg) split at 4 KiB boundaries. Reads and writes can overlap. Read beats can interleave across IDs. The writer accepts responses in order.

| Build parameter | Choices | Default |
| --- | --- | --- |
| `CORE` | 0 exact log, 1 direct log, 2 standard. Use names with Make. | `exact` |
| `A_BITS`, `B_BITS` | Independently 4 or 8, signed two's complement | 8, 4 |
| `ROWS` | 1, 2, 4, 8 or 16 physical rows × 16 columns | 16 |
| `A_PANEL` | 1 enables four cached A tiles for K ≤ 64, otherwise normal DMA | 0 |
| `CONVERTERS` | RTL parameter for parallel requantizers, powers of two from 16 to 256 | 16 |
| `INPUT_DEPTH` | Reserved or ready A/B pairs | 8 |
| `OUTPUT_DEPTH` | C tile slots, 1 KiB each | 1 |
| `MAX_READ_OUTSTANDING` | Tagged reads in flight | 16 |
| `MAX_WRITE_OUTSTANDING` | Bursts in flight across C tiles | 24 |

Eight W4A8 pairs normally generate 16 read bursts. Six wide tiles generate 24 writes when aligned. For F2, use a distinct ID for each live read and [keep outstanding reads at or below 32](https://awsdocs-fpga-f2.readthedocs-hosted.com/latest/hdk/docs/AWS-Shell-ERRATA.html). Software can change M, N, K, output flags and buffer addresses for each job.

INT8 gives activations more range. INT4 halves weight storage relative to INT8. The CPU provides quantized integers with zero represented by zero. No scale, zero-point correction, bias or activation is applied by the array.

## Submit one job

1. Pack A and B and reserve C in device-visible memory. Keep all three mapped and A/B unchanged until completion. Each base must be 64-byte aligned. Pass device-visible byte addresses. A CPU pointer alone is insufficient. C must be readable, writable and disjoint from both inputs.
2. Check STATUS and FORMAT. While idle, write the addresses, dimensions and FLAGS, then write 1 to CONTROL.
3. Poll STATUS until DONE or ERROR. On success, synchronize C for CPU access, unpack and crop. A timeout does not cancel DMA. On fault, discard C. The controller drains active AXI transactions before reporting a DMA error, but a failed job has no guaranteed final readback. Ensure posted writes have cleared before releasing memory. Reset only when idle or together with the bus.

| Byte offset | Register | Meaning |
| --- | --- | --- |
| `0x00` | CONTROL | Write 1 to start and clear old status, or 2 to acknowledge while idle. |
| `0x04` | STATUS | Bits 0 BUSY, 1 DONE, 2 ERROR, 3 core present, 7–4 fault code. |
| `0x08/0x0C`, `0x10/0x14`, `0x18/0x1C` | A, B, C | Each address occupies two words, low then high. |
| `0x20/0x24/0x28` | M, N, K | Positive 32-bit element counts. K must match across inputs. |
| `0x2C` | FLAGS | Bit 0 selects INT32. Otherwise bits 5–1 select a right shift of 0–31, rounded to nearest with ties away from zero, then saturated to A's width. |
| `0x30` | FORMAT | Bytes low to high are A bits, 16, B bits and core ID. |

Writes while busy return SLVERR. Faults are 1 missing core, 2 zero dimension, 3 alignment, 4 range or overlap, 5 read or fence, 6 write and 7 unsafe K. The hardware accepts K up to `2147483647 >> (A_BITS + B_BITS - 2)`, or 2,097,151 for W4A8. M and N can each reach 4,294,967,295 individually if all padded ranges fit in the address space and available memory.

### Host buffers

Both tiles and their elements are row-major. Pad to 16×16 tiles with zero. The first INT4 value occupies the low nibble. INT32 uses little-endian words. Output padding is zero. For an R×S matrix reserve `ceil(R/16) × ceil(S/16) × 32 × bits` bytes.

For different widths, pass `a_bits` and `b_bits` to `prepare`, `bits` and `b_bits` to `buffer_sizes` and `submit`, and `bits` to `unpack_output`. The core is selected by the bitstream. `submit` checks the operand widths and tile size.

The [F2 demo](fpga/aws/demo.py) maps one 4 KiB page. Its CPU base is `va` and its DMA base is `pa`. For the example above, A starts at offset 0, B at 256 and C at 384. The page holds 1,408 bytes of payload. For this example on a coherent host, `open_card` provides `read32`, `write32`, `va` and `pa`. This excerpt assumes successful completion. Keep the mapping alive on timeout.

```python
import ctypes as ct

sa, sb, sc = sizes
ct.memmove(va, job.a + job.b, sa + sb)
core = ("exact", "direct", "standard")[read32(matrix.FORMAT) >> 24]
matrix.submit(read32, write32, pa, pa + sa, pa + sa + sb, job.m, job.n, job.k, wide=True)
matrix.wait(read32)
c_bytes = ct.string_at(va + sa + sb, sc)
flat = matrix.unpack_output(c_bytes, job.m, job.n, wide=True)
rows = [flat[i:i+job.n] for i in range(0, len(flat), job.n)]
assert rows == golden.matmul(a, b, core=core, wide=True)
```

## Golden model

[golden.matmul](host/golden.py) operates on signed rows without tiling, DMA or timing. Its default is the INT32 mathematical result. Pass `wide=False, shift=4` for a packed result. Both `standard` and `exact` must match ordinary multiplication. `direct` must match its rounded log arithmetic, and the benchmark separately measures its error against ordinary multiplication.

```pycon
>>> golden.matmul([[35, -35, -35]], [[6], [3], [3]])
[[0]]
>>> golden.matmul([[35, -35, -35]], [[6], [3], [3]], core="direct")
[[1]]

```

[Replay](tb/tb_matrix_replay.sv) drives the processor ports with [host-packed jobs](bench/replay.py), then checks every 64-byte output beat including padding. It makes no assumptions about the number of pipeline stages. The model places each 16 KiB region above 4 GiB, starting 64 bytes before a page boundary to exercise burst splits. The [processor bench](tb/processor_memory.svh) separately checks stalls, transaction limits, fence ordering and recovery after injected errors.

## Verification and synthesis

Run `make bounds` to check descriptor limits for all four operand widths and 20,474 rounding cases. `make prove-rounding` uses Yosys SAT to compare both output widths with an independent quotient and guard-bit model over all INT32 inputs and shifts 0–31.

`make diagnose GROUP=regression JOBS=3` writes a separate `regression.csv` with 102 profiles. Each core runs six shapes with minimum latency, response delays of 64/96, three idle clocks between reads or writes, and both delays plus both gaps. Four additional cases cover packed edges, short K with output pressure and split pages. Compare all fields except `simulation_s` across revisions.

Run `make diagnose JOBS=3` for the W4A8 sweeps or `make diagnose GROUP=writes` for one group. Use `JOBS=1` to serialize. `make accuracy` checks signed products, cancellation, clipping and long reductions in Python. `make storage` counts generic cells before FPGA mapping. Results land in `build/diagnostics/*.csv` and the CI artifact `processor-diagnostics`.

| Group | Question it isolates |
| --- | --- |
| `panel` | Compare A reuse with normal reads, including the K=64/65 boundary |
| `converters` | How does parallel requantization affect the packed rectangle? |
| `vector`, `partial` | How many row groups can the processor skip at M=1 or M=21? |
| `core`, `rows` | How much do the arithmetic path and physical row count change job time? |
| `edge_m`, `edge_n`, `edge_k`, `reuse` | Which shapes waste lanes or fetch the same bytes again? |
| `page` | Does a 4 KiB split add exactly one burst without changing the result? |
| `read_delay`, `write_delay`, `read_gap`, `write_gap`, `mixed` | Is the bottleneck response latency or spacing between data beats? |
| `inputs`, `reads`, `outputs`, `writes`, `overlap` | Do more slots or more in-flight requests remove stalls? |
| `pack`, `pack_slow`, `pack_many` | When do fewer writes repay 16 clocks of conversion? |

The diagnostic table reports BUSY clocks. The script checks that startup, issue, input waits, drain (including conversion), output waits and tail sum to BUSY. Wall time in `simulation_s` excludes compilation. **In** combines missed input handoffs within and between C tiles. **Out** counts clocks a completed result waits for space. **Overlap** counts write beats during issue. **Lane%** measures useful spatial lanes per issue. **Reread bytes** counts duplicate input bytes across both operands. CSV `tail` runs from the last capture through completion. Counts can overlap.

### Shape, traffic and host benchmarks

The processor passes the valid row count with each pair. It issues `ceil(valid_rows / ROWS)` groups. Unissued sums are stale, so the output FIFO always masks invalid rows. Standalone comparison and UVM drive 16 valid rows to check every padded lane. Yosys 0.23 `synth -top tile_issue` with direct W4A8 and one physical row grew from 6,164 to 6,178 generic cells. With 16 rows it stayed at 6,044. All five row counts retained 13 logic levels in `ltp -noff`.

Run `python3 -m bench.traffic` to check 23 small RTL profiles and generate `build/diagnostics/traffic_model.csv`. The [event model](bench/traffic.py) assumes aligned direct W4A8, default buffer sizes and ordered responses. It tracks input reservations, beat spacing, tile release, write credits and the readback fence. See the [model CSV](bench/traffic_model_w4a8.csv) and [RTL panel CSV](bench/panel_w4a8.csv). The large shapes, B caching and full drain overlap below are model estimates.

- For M=1, K=N=4096, all five arrays take 1,049,888 ideal clocks. One row uses all its lanes. Sixteen rows also handle M=16 in that time and M=128 in 8,398,880 clocks. Raising N to 11008 takes 2,821,520 clocks at M=1 or 16 on the full array.
- `make diagnose GROUP=panel` measures actual RTL. With `A_PANEL=1`, the first column stores each A block on FIFO pop. Later columns reserve slots with A already credited. Ordered dispatch ensures that all hits follow the fill and precede replacement by the next row. No cache entry survives logically into another command. K above 64 takes the normal path. Run `make golden CORE=direct A_PANEL=1` to check reordered responses.
- The rectangle uses 768 B of a 1 KiB panel. Reads fall from 6,912 B to 3,840 B. Ideal and delayed runs retain 272 and 496 clocks. With three idle clocks per read beat, A reuse cuts 463 clocks to 303. Isolated FIFO mapping grew from 124 to 2,206 logic LUTs and 228 to 375 RAM32M16 primitives, so this is opt-in.
- A modeled B cache (1,152 B) alone would reduce reads to 5,760 B, or 2,688 B with both panels. The model assumes sufficient ports. At K=4096 an A panel alone would need 64 KiB.
- Full overlap of the five intermediate drains would cut 272 clocks to 247, with no gain at that slow read rate. It would require preserving edge sizes and the final flag and protecting the previous result if writes stall. The RTL keeps the current handoff.
- Direct consumes 24 B per clock on full tiles, exact 12. Three idle clocks per beat supply 16. Additional FIFO entries only postpone direct starvation.

Run `python3 -m bench.host_time` to measure Python packing, mock submission, mock polling and unpacking separately. Submission uses two reads and eleven writes. `wait(read32, spin_reads=1)` allows one immediate retry before the usual 1 ms sleeps. Default zero preserves polling behavior. Mock callbacks exclude PCIe, mapping and DMA costs.

The packed rectangle took 356, 308, 284 and 266 BUSY clocks with 16, 32, 64 and 256 converters respectively. Early-flattened formatter costs were 37,232, 48,706, 78,840 and 210,432 generic cells respectively. The default keeps 16. Local register enables select the destination group. This cut the isolated 16-converter formatter from 49,083 to 38,273 generic cells and 24,899 to 14,489 LUTs in Yosys 0.23 at unchanged latency. Removing the invalid-cycle output mask saved no additional mapped LUTs.

Run from the repository root with Python 3.9+, Make, Icarus and Yosys.
Simulations compile in private directories so concurrent profiles cannot truncate a running binary.
Golden and comparison runs retain unique folders under `build/`. The runner prints elapsed time every ten seconds.
On Icarus 11 a continuous assignment from a constant unpacked register-array word directly to a port can leave it unknown. Keep the packed tags, grouped dimension outputs and procedural accumulator read when refactoring.

```sh
python3 run.py sim --bench array --core exact   # exhaustive W4A8, no DMA
python3 run.py sim --bench regs                 # AXI-Lite only
make compile CORE=direct A_BITS=8 B_BITS=4 ROWS=16
make golden CORE=direct           # one core
make stress CORE=exact ROWS=4 A_PANEL=1 INPUT_DEPTH=3 OUTPUT_DEPTH=3 \
  MAX_READ_OUTSTANDING=5 MAX_WRITE_OUTSTANDING=7 SEED=927 EXTRA_JOBS=80
make -j3 golden-all               # three independent simulations
make test CORE=exact A_BITS=4 B_BITS=4 ROWS=4
make profile CORE=direct TRACE=1
make profile CORE=direct READ_DELAY=64 WRITE_DELAY=96
make profile CORE=direct READ_DELAY=64 WRITE_DELAY=96 INPUT_DEPTH=1 OUTPUT_DEPTH=1 MAX_READ_OUTSTANDING=1 MAX_WRITE_OUTSTANDING=1
python3 bench/compare.py --sim-only --m 17 --k 35 --n 33
python3 bench/compare.py --liberty /path/to/cells.lib
make uvm CORE=exact               # Xcelium
make synth TOP=matrix_processor
make fpga TOP=matrix_array ROWS=1
vivado -mode batch -source fpga/compare.tcl -tclargs exact 16 4.0
```

`make profile` uses W4A8. `READ_DELAY` and `WRITE_DELAY` add clocks beyond the minimum one-cycle response after AR or after both AW and the last W. Each burst waits independently. These synthetic delays are adjustable and do not model a specific PCIe link.

- `busy` includes the final readback. `reads` and `writes` count 64-byte beats. `peak_ar` and `peak_aw` count outstanding bursts.
- `issue` counts array issue clocks, including padded lanes. `input_wait` excludes initial fill and tile boundaries. `handoffs` counts simultaneous result and next-pair transfers. `peak_input` includes slots still filling.
- `TRACE=1` prints [cycle-by-cycle handshakes](docs/diagrams/command.svg). `pair` and `capture` mark core input and output acceptance. `release` marks the last accepted address and data for intermediate tiles and the last successful write response for the final tile.

The CSV in `build/bench/` reports tile-interface clocks and relative Frobenius error against integer math. Generic cells and combinational levels are estimates. Use the same Liberty library for ASIC cell area, or compare routed Vivado utilization and timing in `build/vivado/`. To change the time limits, set `SIM_TIMEOUT` or `SYNTH_TIMEOUT` in seconds.

### Area and accuracy experiments

```sh
python3 -m bench.area --block mul84 mul44 exact direct digit_decode decode7 round acc pe row
python3 -m bench.area --block array multiply multiply8 processor --flow rtl early late xcup --jobs 3
python3 -m bench.area --block multiply multiply8 --core standard --flow xcup_nd
python3 -m bench.area --block fifo panel descriptor writer output_fifo --flow xcup
python3 -m bench.area --block formatter formatter32 formatter64 formatter256 --flow early
python3 -m bench.log_sweep --rows 16
python3 -m bench.log_sweep --approx
python3 -m bench.log_sweep --acc
```

Each run prints a private directory with scripts or logs and CSV results. To repeat the old probes, extract `git archive fa48042 rtl` into an empty directory and give `bench.area` its `rtl` path with `--rtl` and `--legacy-clear`. The latter switches the scalar, PE and row probes. Use `--jobs 1` for large designs on smaller machines. Unused logic is pruned for the single PE. Every external data bit in the integrated tests is variable.

- [Original](bench/area_fa48042_yosys023.csv), [modular exact](bench/area_mod64_yosys023.csv) and [optimized](bench/area_final_yosys023.csv) are Yosys 0.23 snapshots. The integrated optimized tops are from 79fba49, before adding the optional panel. Standalone FIFO rows use f982494. Wall times depend on concurrent jobs. Blank entries are unmeasured or inapplicable. `rtl` counts word operators before mapping. `early` flattens during synthesis. `late` maps modules first as in `make compare`. Generic totals equal FF plus combinational cells. Mux counts are subsets. The optimized wrapper totals for early versus late were 163,184 vs 174,710 exact, 226,878 vs 231,271 direct and 167,457 vs 167,676 standard. Cross-module optimization changes the ranking.
- `xcup` reports logic LUTs, FD registers, CARRY4, MUXF, RAM and DSP primitives separately. `xcup_nd` disables DSPs. These counts vary with source order and tool version. Do not sum isolated blocks or infer MHz from generic depth. Default complete processor LUT/DSP counts were 54,434/12 exact, 63,438/12 direct and 38,628/268 standard. In that snapshot the three 29-bit descriptor count multiplications explain the 12 common DSPs. The longest generic processor path (98 cells) ran from M through validation and launch to address state. The wrapper path (42 cells) ran through requantization. Neither is routed timing.
- [Array sweep](bench/log_sweep_yosys023.csv) compares unwrapped scales 32 and 18 with modular 61. Unmasked LUT counts were 17,970, 11,478 and 10,166. Tying absent high digits low reduced the last to 7,347. The two shifts for W4A8 are 0 and 4. The 8-bit shift is needed only for two high digits. Sharing eight positive reconstructions per row in direct mode raised LUTs from 16,867 to 19,008 and added one selection stage.
- Direct at 3…7 fractional bits had worst W4A8 errors of 64, 26, 12, 8 and 3. Relative Frobenius errors were 3.78%, 1.40%, 0.73%, 0.49% and 0.18% on the K=64 uniform case. [One-row alternatives](bench/approx_yosys023.csv) show Mitchell saves LUTs but raises the worst error to 64. Eight-segment interpolation used 16 DSPs and more LUTs. Keep seven bits pending task-level evidence.
- [Accumulator sweep](bench/acc_sweep_yosys023.csv) compares sign restoration, folding subtraction into the add and clearing the feedback first. The last used 47 LUTs in the isolated digit-plus-sum probe, folding used 49. For W4A8 use `1 + bit_length(1024 × K)` signed bits to include the positive extreme. K of 256, 1024, 4096, 8192, 16384 and 65536 needs 20, 22, 24, 25, 26 and 28 bits respectively. Those are probe widths only. Production retains INT32 and the hardware and host K checks.

### Processor simplification

Use the current harness with both RTL trees. The starting local tree at `d418984` matched published `6c087c8` byte for byte.

```sh
mkdir -p build/before
git archive 6c087c8 rtl | tar -x -C build/before
python3 -m bench.area --block processor --flow xcup --jobs 1 --rtl build/before/rtl
python3 -m bench.area --block processor --flow xcup --jobs 1
make diagnose GROUP=regression JOBS=3
```

The default exact build saved 8,079 logic LUTs, 128 FFs, four RAM32M16s and seven CARRY4s. MUXF count rose from 1,843 to 1,945. Yosys `--flow early` reported 98 → 94 generic levels from dimension registers through descriptor validation to address state. Generic combinational gates increased from 198,306 to 201,765. The FPGA mapping can use register clears directly. The new per-lane control signals still need placement and timing checks.

- Removing destination tags alone mapped to 54,379 LUTs. Narrowing the two K operands as well gave 54,342. W4A8 retained 12 DSPs.
- Both signed-bias rounding variants passed SAT for INT4 and INT8. They used 54,742 and 54,488 LUTs in isolation on the original processor. Even the split shift raised the combined design from 54,342 to 54,534. The original magnitude converter stays.
- Masking only the selected beat mapped to 46,197 LUTs on the original processor but lengthened the isolated generic WDATA path from five to ten levels. Clearing padding on capture keeps five levels to WDATA. Its seven-level local path ends on snapshot control. Packed and wide modes still share one slot.

These are pre-route estimates. The testbench compares every output byte, including the zero padding, and checks the final readback before DONE. Response delay moves the first eligible response. A gap inserts idle clocks between beats.

### Three ways to multiply −117 by 7

Standard sign-extends the 12-bit result −819. Exact splits −117 (0x8B) into low −5 and high −7. The signed low nibble borrows 16, so add one to the upper nibble −8. Codes for 5 and 7 are 14 and 43. Addresses 57 and 22 decode to 35 and 49. Both terms are negative. The accumulator receives −35 then −784, totaling −819.

Direct adds 879 and 359, giving 1,238 = 9 × 128 + 86. The inverse ROM gives 26,102. Its top 11 bits are 1,631. Append a guard zero, then shift right by 10 − 9. The result is 1,631, or integer 815 with guard 1. Negative rounding produces −816. Repeating 64 times gives −52,224 versus −52,416. The error reaches the 3K bound.

## AWS F2

Use an [AWS F2 HDK checkout](https://github.com/aws/aws-fpga/tree/f2) with the matching Vivado tools. Source its `hdk_setup.sh`, return to this repository and run

```sh
CL_DIR=$(python3 fpga/aws/stage.py --core exact) && export CL_DIR
make -C "$CL_DIR/verif/scripts" "$(basename "$CL_DIR")_base_test" XSIM=1
(cd "$CL_DIR/build/scripts" && ./aws_build_dcp_from_cl.py -c "$(basename "$CL_DIR")")
```

Create and load the AFI using the [AWS build flow](https://github.com/aws/aws-fpga/blob/f2/hdk/README.md). On the F2 host, set up the current F2 SDK and enable AppPF bus mastering. The demo requires access to physical page numbers and permission to lock memory.

```sh
sudo python3 -m fpga.aws.demo --slot 0
```

The demo writes addresses and dimensions through OCL BAR0. PCIM reads A and B and writes C in one pinned 4 KiB host page. Expect `[[10, -28], [19, -64]]`. Keep the process and mapping alive through completion. Larger jobs require appropriate DMA mappings. The demo retries polling timeouts, but an unhandled DMA fault can unwind the mapping without a successful fence. Use platform-specific recovery before freeing memory in production. Function-level reset does not drain active requests.

## Source file map

### Processor

Follow the [top-level diagram](docs/diagrams/architecture.svg) from START to writeback.

| `rtl/processor/` | Responsibility |
| --- | --- |
| [matrix_processor.sv](rtl/processor/matrix_processor.sv) | Connects the command registers, DMA engines, queues and multiply core for one job. |
| [matrix_regs.sv](rtl/processor/matrix_regs.sv) | Locks CPU arguments on START and exposes status over AXI4-Lite. |
| [matrix_descriptor.sv](rtl/processor/matrix_descriptor.sv) | Checks dimensions and address ranges, then derives padded tile counts and strides. |
| [matrix_address.sv](rtl/processor/matrix_address.sv) | Generates A and B addresses in output row, column and K order. |
| [matrix_scheduler.sv](rtl/processor/matrix_scheduler.sv) | Reserves a slot on A and advances the address generator on B. |
| [matrix_read_dma.sv](rtl/processor/matrix_read_dma.sv) | Splits reads at pages and maps each live ID to its FIFO slot, next bank and expected end. |
| [matrix_input_fifo.sv](rtl/processor/matrix_input_fifo.sv) | Counts returned beats per slot and releases complete pairs to the core in request order. |
| [matrix_dispatch.sv](rtl/processor/matrix_dispatch.sv) | Saves the final flag and edge sizes, holding off result acceptance when the output is full. |
| [matrix_multiply.sv](rtl/processor/matrix_multiply.sv) | Accepts successive K blocks for one C tile and connects the four compute stages below. |
| [matrix_output_fifo.sv](rtl/processor/matrix_output_fifo.sv) | Zeros padded lanes and holds each tile until its payload is accepted. |
| [matrix_write_dma.sv](rtl/processor/matrix_write_dma.sv) | Owns the C pointer, sends AW and W independently and tracks replies across tiles. |
| [matrix_completion.sv](rtl/processor/matrix_completion.sv) | Starts validated jobs, orders final writes by readback and drains active transfers on fault. |

Read replies can interleave because the ID selects a reserved slot. Only a complete head can leave, including on a panel hit. The core finishes one reduction at a time and the output queue also releases in order. Consequently tile number `t` always writes to `C + t × tile_bytes` regardless of either queue depth.

The writer loads the locked C base on valid launch. On a nonfinal `tile_done` it advances by 1,024 bytes wide or `32 × A_BITS` bytes packed. The old address applies through the last AW and W handshakes, even on same-edge replacement. Neither partial bursts nor delayed replies move it. The last base stays available for the final 64-byte readback.

The descriptor rejects an oversized K before considering range faults. For W4A8, K ≤ 2,097,151 permits up to 131,072 K tiles, requiring 18 bits. Only the A and B range products use this narrower operand. Raw validation, strides, the 29 × 29 C count, all 57-bit products and 67-bit last-byte checks retain their full widths.

The one-slot FIFO gives each 32-bit lane a synchronous clear on `capture && pad` and a load on other captures. Without capture every lane holds, including when W stalls. Packed beats use each stored lane’s low bits. Deeper queues keep masked 512-bit row writes so Yosys can infer distributed RAM. No extra cycle or format flag is required.

### Compute core

Inside [matrix_multiply.sv](rtl/processor/matrix_multiply.sv), the [four stages](docs/diagrams/compute.svg) are issue, array, accumulation and result formatting.

| `rtl/compute/` | Responsibility |
| --- | --- |
| [tile_issue.sv](rtl/compute/tile_issue.sv) | Selects one A column and B row per issue, cycling through row groups and digit pairs. |
| [matrix_array.sv](rtl/compute/matrix_array.sv) | Broadcasts operands to the selected lanes, delays tags and implements the standard multiplier. |
| [log_encode.sv](rtl/compute/log_encode.sv) | Encodes an operand or digit once per row or column, keeping sign and zero flags. |
| [log_exact.sv](rtl/compute/log_exact.sv) | Adds digit log codes, decodes an exact signed product and shifts it by digit position. |
| [log_direct.sv](rtl/compute/log_direct.sv) | Adds whole-operand log codes and reconstructs a rounded product by lookup and shift. |
| [log_tables.sv](rtl/compute/log_tables.sv) | Contains the generated log and inverse lookup tables used by both log paths. |
| [accumulator.sv](rtl/compute/accumulator.sv) | Initializes each row group on its first term and adds later terms to the same INT32 sums. |
| [tile_result.sv](rtl/compute/tile_result.sv) | Exposes INT32 immediately or converts one row per clock, then holds C until accepted. |
| [requantize.sv](rtl/compute/requantize.sv) | Right-shifts one sum, rounds ties away from zero and clamps to the output width. |

### Host and FPGA

- [matrix.py](host/matrix.py) packs tiles, submits commands and unpacks C. [golden.py](host/golden.py) computes expected results from ordinary matrix rows.
- [stage.py](fpga/aws/stage.py) prepares the F2 project. [matrix_ports.svh](fpga/aws/matrix_ports.svh) wires the shell's OCL and PCIM ports to the processor.
- [smoke.sv](fpga/aws/smoke.sv) exercises the F2 shell simulation. [demo.py](fpga/aws/demo.py) runs the same example on a card.
- [compare.tcl](fpga/compare.tcl) places and routes the multiply core alone in Vivado and reports timing and utilization.

### Benchmarks and tests

- [area.py](bench/area.py) maps live-port [probes](bench/area.sv) and production modules. [log_sweep.py](bench/log_sweep.py) builds isolated variants with [shared reconstruction](bench/shared.svh), [approximate inverses](bench/approx.sv) and [accumulation probes](bench/acc_sweep.sv).
- [traffic.py](bench/traffic.py) checks an event model against RTL. [host_time.py](bench/host_time.py) times Python with mock registers.

- [diagnose.py](bench/diagnose.py) varies one processor setting at a time. [accuracy.py](bench/accuracy.py) checks numerical edge cases. [storage.py](bench/storage.py) counts flip-flops and logic for queues, scheduling and DMA.
- [compare.py](bench/compare.py) compares cores on identical inputs. [reference.py](bench/reference.py) generates and scores tiles. [measure.py](bench/measure.py) runs Icarus and Yosys. [tb_benchmark.sv](bench/tb_benchmark.sv) counts clocks without DMA stalls.
- [pipeline.py](bench/pipeline.py) estimates throughput bounds and FIFO coverage analytically.
- [replay.py](bench/replay.py) creates host jobs and compares all output bytes. [tb_matrix_replay.sv](tb/tb_matrix_replay.sv) runs them through AXI with page splits.
- [tb_matrix_processor.sv](tb/tb_matrix_processor.sv) submits and checks entire jobs. [processor_memory.svh](tb/processor_memory.svh) models AXI delays and faults and records timing.
- [tb_matrix_descriptor.sv](tb/tb_matrix_descriptor.sv) tests large dimensions, aliasing, overflow and fault priority without allocating buffers. [tb_requantize.sv](tb/tb_requantize.sv) exercises rounding and saturation. [requantize_spec.sv](tb/requantize_spec.sv) supplies the independent SAT check.
- [tb_matrix_regs.sv](tb/tb_matrix_regs.sv) tests register handshakes and locking. [tb_matrix_array.sv](tb/tb_matrix_array.sv) sweeps signed products and checks tag timing.
- [test_matrix.py](host/test_matrix.py) checks packing, command handling and the F2 client with emulated registers and a memory page. [test_golden.py](host/test_golden.py) checks the arithmetic reference.

<details>
<summary>Tile-level UVM files</summary>

- [run.sh](tb/uvm/run.sh) invokes Xcelium. [tb_matrix_uvm.sv](tb/uvm/tb_matrix_uvm.sv) connects the multiply core and watchdog.
- [matrix_cfg.sv](tb/uvm/matrix_cfg.sv) defines widths and tile types. [matrix_if.sv](tb/uvm/matrix_if.sv) exposes pins and checks stalled transfers.
- [matrix_item.svh](tb/uvm/matrix_item.svh) describes a transfer or reset. [matrix_sequence.svh](tb/uvm/matrix_sequence.svh) generates directed and randomized cases.
- [matrix_driver.svh](tb/uvm/matrix_driver.svh) applies inputs and stalls. [matrix_monitor.svh](tb/uvm/matrix_monitor.svh) records handshakes and coverage.
- [matrix_scoreboard.svh](tb/uvm/matrix_scoreboard.svh) rebuilds sums and checks every result lane. [matrix_test.svh](tb/uvm/matrix_test.svh) connects components and runs the sequence. [matrix_uvm_pkg.sv](tb/uvm/matrix_uvm_pkg.sv) groups the classes in compile order.

</details>

### Build tools

- [Makefile](Makefile) exposes targets and build parameters. [run.py](run.py) selects sources and invokes the simulators and synthesis tools.
- [gen_log_tables.py](scripts/gen_log_tables.py) generates or checks the ROMs. [check_diagrams.py](scripts/check_diagrams.py) checks local documentation links, diagram filenames and module coverage.
- [setup-msys2.cmd](scripts/setup-msys2.cmd) installs Icarus and Yosys on Windows. [rtl.yml](.github/workflows/rtl.yml) defines the GitHub Actions regressions.
