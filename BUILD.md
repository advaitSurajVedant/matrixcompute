# CPU interface and build

## Choose a build

[Top level](rtl/processor/matrix_processor.sv) uses one rising-edge clock and active-high synchronous reset. The 32-bit AXI4-Lite slave accepts commands. The AXI4 master uses 64-bit byte addresses, 512-bit data, ID zero and 1–4 beat INCR bursts. The [DMA engines](docs/diagrams/dma.svg) split at 4 KiB boundaries. Reads and writes can overlap. Responses for each direction must arrive in order.

| Build parameter | Choices | Default |
| --- | --- | --- |
| `CORE` | 0 exact log, 1 direct log, 2 standard. Use names with Make. | `exact` |
| `A_BITS`, `B_BITS` | Independently 4 or 8, signed two's complement | 8, 4 |
| `ROWS` | 1, 2, 4, 8 or 16 physical rows × 16 columns | 16 |
| `INPUT_DEPTH` | Reserved or ready A/B pairs | 8 |
| `OUTPUT_DEPTH` | C tile slots, 1 KiB each | 2 |
| `MAX_READ_OUTSTANDING` | Ordered reads in flight | 16 |
| `MAX_WRITE_OUTSTANDING` | Bursts in flight for the head C tile | 4 |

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
- `issue` counts array issue clocks, including padded lanes. `input_wait` counts missed pair handoffs within a tile. `output_wait` counts ready first pairs blocked by a full result FIFO. `write_issue_overlap` counts W handshakes during issue.
- `TRACE=1` prints [cycle-by-cycle handshakes](docs/diagrams/command.svg). `pair` and `capture` mark core input and output acceptance. `release` marks the last successful write response for a tile.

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
