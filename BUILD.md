# CPU interface and build

Jump to the [source file map](#source-file-map).

## Running a linear layer

One command multiplies M token rows of width K by weights with N output channels.

1. **Prepare** signed INT8 activations `A[M,K]` and INT4 weights `B[K,N]`. Transpose weights stored as `[N,K]` first. [matrix.prepare](host/matrix.py) validates and tiles quantized integers.
2. **Map** the padded lengths from `matrix.buffer_sizes`. The application owns DMA mapping and synchronization. In the [F2 demo](fpga/aws/demo.py), `open_card` attaches BAR0 and maps one page. Copy via CPU address `va` and submit device addresses based on `pa`.
3. **Run** with `matrix.submit` using register callbacks `read32` and `write32`. Keep the handle and mappings live through `matrix.wait`. Follow the [buffer lifetime rules](#submit-one-job) on timeout or fault.
4. **Check** the result after synchronizing C. Reshape the flat list from `matrix.unpack_output` to `[M,N]`. Compare with [golden.matmul](#golden-model) using matching core, widths, output mode and shift. Apply scales, bias and activation in software.

Start with `wide=True` for INT32 sums. Set it explicitly for sizing, submission, unpacking and verification. The host helpers default to packed output while the reference defaults to INT32.

## Choose a build

[Top level](rtl/processor/matrix_processor.sv) uses one rising-edge clock and active-high synchronous reset. The 32-bit AXI4-Lite slave accepts commands. The AXI4 master uses 64-bit byte addresses, 512-bit data, a distinct ID per active read, write ID zero and 1–4 beat INCR bursts. The [DMA engines](docs/diagrams/dma.svg) split at 4 KiB boundaries. Reads and writes can overlap. Read beats can interleave across IDs. The writer accepts responses in order.

| Build parameter | Choices | Default |
| --- | --- | --- |
| `CORE` | 0 exact log, 1 direct log, 2 standard. Use names with Make. | `exact` |
| `A_BITS`, `B_BITS` | Independently 4 or 8, signed two's complement | 8, 4 |
| `ROWS` | 1, 2, 4, 8 or 16 physical rows × 16 columns | 16 |
| `INPUT_DEPTH` | Reserved or ready A/B pairs | 8 |
| `OUTPUT_DEPTH` | C tile slots, 1 KiB each | 1 |
| `MAX_READ_OUTSTANDING` | Tagged reads in flight | 16 |
| `MAX_WRITE_OUTSTANDING` | Bursts in flight across C tiles | 24 |

All queue depths and outstanding limits are positive build-time integers. They do not change the host interface. Eight pairs normally generate 16 read bursts. One wide tile normally generates four write bursts.

INT8 gives activations more range. INT4 halves weight storage relative to INT8. The CPU provides quantized integers with zero represented by zero. No scale, zero-point correction, bias or activation is applied by the array.

## Submit one job

1. Pack A and B and reserve C in device-visible memory. Keep all three mapped and A/B unchanged until completion. Each base must be 64-byte aligned. C must be readable, writable and disjoint from both inputs.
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

Writes while busy return SLVERR. Faults are 1 missing core, 2 zero dimension, 3 alignment, 4 range or overlap, 5 read or fence, 6 write and 7 unsafe K. The maximum safe K is `2147483647 >> (A_BITS + B_BITS - 2)`, or 2,097,151 for W4A8.

### Host buffers

Both tiles and their elements are row-major. Pad to 16×16 tiles with zero. The first INT4 value occupies the low nibble. INT32 uses little-endian words. Output padding is zero. For an R×S matrix reserve `ceil(R/16) × ceil(S/16) × 32 × bits` bytes.

[Python helpers](host/matrix.py) now default to A8/B4. For other builds set `a_bits` and `b_bits` in `prepare`, `bits` and `b_bits` in `buffer_sizes` and `submit`, and `bits` in `unpack_output`. This packing example runs without a card.

```python
from host import matrix

job = matrix.prepare([[1, -2, 3], [4, -5, 6]], [[1, -2], [3, 4], [5, -6]])
sizes = matrix.buffer_sizes(job.m, job.n, job.k, wide=True)
assert sizes == (256, 128, 1024)
```

Copy `job.a` and `job.b` into the mapped buffers before submission. The [F2 client](fpga/aws/demo.py) supplies the register callbacks, DMA addresses and output bytes used below.

```python
matrix.submit(read32, write32, addr_a, addr_b, addr_c, job.m, job.n, job.k, wide=True)
matrix.wait(read32)
# Read the completed C buffer into c_bytes here.
values = matrix.unpack_output(c_bytes, job.m, job.n, wide=True)
assert values == [10, -28, 19, -64]
```

## Golden model

[golden.matmul](host/golden.py) operates on signed rows without tiling, DMA or timing. Its default is the INT32 mathematical result. Pass `wide=False, shift=4` for a packed result. Both `standard` and `exact` must match ordinary multiplication. `direct` must match its rounded log arithmetic, and the benchmark separately measures its error against ordinary multiplication.

```python
from host import golden

assert golden.matmul([[35, -35, -35]], [[6], [3], [3]]) == [[0]]
assert golden.matmul([[35, -35, -35]], [[6], [3], [3]], core="direct") == [[1]]
```

[Replay](tb/tb_matrix_replay.sv) drives the processor ports with [host-packed jobs](bench/replay.py), then checks every 64-byte output beat including padding. It makes no assumptions about the number of pipeline stages. The model places each 16 KiB region above 4 GiB, starting 64 bytes before a page boundary to exercise burst splits. The [processor bench](tb/processor_memory.svh) separately checks stalls, transaction limits, fence ordering and recovery after injected errors.

## Verification and synthesis

Run `make diagnose` to compare W4A8 jobs, or `make diagnose GROUP=outputs` for one sweep. `make accuracy` checks scalar and dot-product errors with Python. `make storage` measures generic cells before FPGA mapping. Each writes CSV under `build/diagnostics/`.

Run from the repository root with Python 3.9+, Make, Icarus and Yosys.

```sh
make compile CORE=direct A_BITS=8 B_BITS=4 ROWS=16
make golden CORE=direct           # one core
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
- `issue` counts array issue clocks, including padded lanes. `input_wait` counts missed pair handoffs within a tile. `output_wait` counts completed results blocked by a full result FIFO. `write_issue_overlap` counts W handshakes during issue.
- `TRACE=1` prints [cycle-by-cycle handshakes](docs/diagrams/command.svg). `pair` and `capture` mark core input and output acceptance. `release` marks the last accepted address and data for intermediate tiles and the last successful write response for the final tile.

The CSV in `build/bench/` reports tile-interface clocks and relative Frobenius error against integer math. Generic cells and combinational levels are estimates. Use the same Liberty library for ASIC cell area, or compare routed Vivado utilization and timing in `build/vivado/`. To change the time limits, set `SIM_TIMEOUT` or `SYNTH_TIMEOUT` in seconds.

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

The demo writes addresses and dimensions through OCL BAR0. PCIM reads A and B and writes C in one pinned 4 KiB host page. Expect `[[10, -28], [19, -64]]`. Keep the process and mapping alive through completion. Larger jobs require appropriate DMA mappings. The demo assumes normal completion. Its reset wiring does not drain active requests on a function-level reset.

## Source file map

### Processor

Follow the [top-level diagram](docs/diagrams/architecture.svg) from START to writeback.

| `rtl/processor/` | Responsibility |
| --- | --- |
| [matrix_processor.sv](rtl/processor/matrix_processor.sv) | Connects the command registers, DMA engines, queues and multiply core for one job. |
| [matrix_regs.sv](rtl/processor/matrix_regs.sv) | Locks CPU arguments on START and exposes status over AXI4-Lite. |
| [matrix_descriptor.sv](rtl/processor/matrix_descriptor.sv) | Checks dimensions and address ranges, then derives padded tile counts and strides. |
| [matrix_address.sv](rtl/processor/matrix_address.sv) | Walks C tiles in row order and computes A, B and C addresses for each K block. |
| [matrix_scheduler.sv](rtl/processor/matrix_scheduler.sv) | Reserves a slot on A and advances the address generator on B. |
| [matrix_read_dma.sv](rtl/processor/matrix_read_dma.sv) | Splits reads at page boundaries and checks each returned burst against its requested length. |
| [matrix_input_fifo.sv](rtl/processor/matrix_input_fifo.sv) | Reserves space before a read and presents a tagged pair only after both tiles arrive. |
| [matrix_dispatch.sv](rtl/processor/matrix_dispatch.sv) | Saves the destination and edge sizes, holding off result acceptance when the output is full. |
| [matrix_multiply.sv](rtl/processor/matrix_multiply.sv) | Accepts successive K blocks for one C tile and connects the four compute stages below. |
| [matrix_output_fifo.sv](rtl/processor/matrix_output_fifo.sv) | Zeros padded lanes and holds each tile until its payload is accepted. |
| [matrix_write_dma.sv](rtl/processor/matrix_write_dma.sv) | Sends address and data independently and tracks outstanding responses across tiles. |
| [matrix_completion.sv](rtl/processor/matrix_completion.sv) | Starts validated jobs, orders final writes by readback and drains active transfers on fault. |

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

- [diagnose.py](bench/diagnose.py) varies one processor setting at a time. [accuracy.py](bench/accuracy.py) checks numerical edge cases. [storage.py](bench/storage.py) counts generic gates for queue and control blocks.
- [compare.py](bench/compare.py) compares cores on identical inputs. [reference.py](bench/reference.py) generates and scores tiles. [measure.py](bench/measure.py) runs Icarus and Yosys. [tb_benchmark.sv](bench/tb_benchmark.sv) counts clocks without DMA stalls.
- [pipeline.py](bench/pipeline.py) estimates throughput bounds and FIFO coverage analytically.
- [replay.py](bench/replay.py) creates host jobs and compares all output bytes. [tb_matrix_replay.sv](tb/tb_matrix_replay.sv) runs them through AXI with page splits.
- [tb_matrix_processor.sv](tb/tb_matrix_processor.sv) submits and checks entire jobs. [processor_memory.svh](tb/processor_memory.svh) models AXI delays and faults and records timing.
- [tb_matrix_regs.sv](tb/tb_matrix_regs.sv) tests register handshakes and locking. [tb_matrix_array.sv](tb/tb_matrix_array.sv) sweeps signed products and checks tag timing.
- [test_matrix.py](host/test_matrix.py) checks packing and command handling. [test_golden.py](host/test_golden.py) checks the arithmetic reference.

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
- [gen_log_tables.py](scripts/gen_log_tables.py) generates or checks the ROMs. [check_diagrams.py](scripts/check_diagrams.py) checks diagram filenames and module coverage.
- [setup-msys2.cmd](scripts/setup-msys2.cmd) installs Icarus and Yosys on Windows. [rtl.yml](.github/workflows/rtl.yml) defines the GitHub Actions regressions.
