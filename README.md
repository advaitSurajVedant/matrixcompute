# MatrixCompute

One CPU command computes `A[M,K] × B[K,N] → C[M,N]`. A and B are signed integers. The processor owns tiling, accumulation and writeback. Software owns quantization, DMA mapping and cropping.

```sh
sudo apt-get install -y python3 iverilog yosys make
make demo                         # 2×3 by 3×2 through the processor
make test CORE=exact              # or direct, standard
make -j3 golden-all               # compare CPU-visible results, all cores
make profile CORE=direct          # includes input DMA and writeback
make compare-fast                 # all three cores, compute only
make compare                      # add Yosys area and depth, JOBS=1 to serialize
```

[CPU interface, buffer layout, Python example and F2 build](BUILD.md)

![Processor stages and rectangular tile layout for W4A8](docs/diagrams/architecture.svg)

## What happens to one job

[Matrix processor](rtl/processor/matrix_processor.sv) connects the following blocks. A transfer happens on a rising edge with both valid and ready high. The scheduler controls the transfers. DMA can fetch the next K block during computation of the current one. Writeback blocks the next output tile.

| Stage | Action and storage in the default build |
| --- | --- |
| [Command](rtl/processor/matrix_regs.sv) | START locks the dimensions, addresses and output settings for one job. [Descriptor logic](rtl/processor/matrix_descriptor.sv) checks ranges, alignment and K before the first read. |
| [Schedule](rtl/processor/matrix_scheduler.sv) | Visit each output tile in row-major order. For tile `C[i,j]`, request `A[i,p]` and `B[p,j]` for increasing `p`. [DMA](rtl/processor/matrix_axi.sv) handles one 64-byte AXI transaction at a time. |
| [Fetch](rtl/processor/matrix_inputs.sv) | Each of two FIFO banks holds 256 bytes of A, 128 of B and seven flag bits. Only the last B beat makes the pair available. The flags mark first and last pairs and the number of valid K terms. |
| [Issue](rtl/compute/tile_issue.sv) | Copy a pair into a separate 384-byte active slot, freeing the FIFO bank. For each valid K index, [broadcast](rtl/compute/matrix_array.sv) a column of A and row of B across the array. |
| [Accumulate](rtl/compute/accumulator.sv) | The first term initializes each sum. Keep 256 INT32 sums (1,024 bytes) across all K blocks. Tags identify the row group and final contribution. |
| [Format](rtl/compute/tile_result.sv) | After the last term retires, expose INT32 directly or [round and saturate](rtl/compute/requantize.sv) one row per clock into a 256-byte packed buffer. Hold until accepted. |
| [Write back](rtl/processor/matrix_output.sv) | Capture one 1,024-byte snapshot, zero padded lanes and write 16 wide or 4 packed beats. Wait for every write response before starting the next C tile. Read back the final beat once per job before DONE. |

For `17×35 × 35×33`, each of six output tiles consumes three pairs with `valid_k = 16, 16, 3`. The bottom-right tile has one useful element. There are **18 pair fetches and six tile writes**. Partial sums stay on chip.

## What controls speed

W4A8 means signed INT4 weights in B and signed INT8 activations in A. The default 16×16 array shares 32 log encoders across 256 lanes. [Broadcast](docs/diagrams/dataflow.svg) starts all lanes together. Lowering `ROWS` reuses physical lanes across row groups while preserving the same tile format.

| W4A8 core | Per K index at 16 rows | Compute clocks | Job clocks, INT32 | Job clocks, packed |
| --- | --- | ---: | ---: | ---: |
| `exact` | Two signed digits of A, five fractional log bits | 133 | 227 | 195 |
| `direct` | One full log product, seven fractional log bits | 70 | 188 | 156 |
| `standard` | One signed multiply | 67 | 185 | 153 |

Measured in [RTL simulation](tb/tb_matrix_processor.sv) for `16×64 × 64×16`. Compute clocks cover the [multiply interface](rtl/processor/matrix_multiply.sv) with continuous input and INT32 output. Job clocks cover BUSY with minimum-latency AXI responses. Both exclude host setup and polling.

[Exact](rtl/compute/log_exact.sv) splits an INT8 input into `16 × high + low` and adds two shifted digit products to the sum. [Direct](rtl/compute/log_direct.sv) reconstructs one approximate product. Over all 4,096 signed W4A8 pairs its worst absolute error is 3, so the INT32 dot product can differ by at most `3 × K` before output conversion.

![Read, issue and writeback timing for exact and direct log cores](docs/diagrams/command.svg)

Each input pair takes 24 clocks to fetch. Exact needs 32 issue clocks per full pair. Direct needs 16 and waits eight for the next pair. The FIFO absorbs short stalls but cannot increase sustained bandwidth. There is no operand cache across C tiles. For the rectangular example, the processor reads 6,912 bytes for 2,688 bytes of distinct inputs.

## Next pipeline experiment

The [pipeline model](bench/pipeline.py) estimates a proposed design. The RTL above remains the baseline. Try `python3 bench/pipeline.py --k 64 --gap 128`.

- Separate input fetching and output writes. Reserve a C bank before issuing the first term of each tile. Carry the bank ID with each operation and release it after the last write response.
- Start with eight W4A8 input pairs (3 KiB) and two INT32 result banks (2 KiB). Eight ready pairs cover a 128-clock interruption at one full pair every 16 clocks. This assumes DMA can refill faster than the array consumes data.
- Test seven stages from operand selection through accumulation. Distribute registered operands to four 8×8 broadcast groups. Keep the accumulator feedback at one clock to avoid stalling consecutive updates.
