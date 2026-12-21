# MatrixCompute

One CPU command computes `A[M,K] × B[K,N] → C[M,N]`. A and B are signed integers. The processor owns tiling, accumulation and writeback. Software owns quantization, DMA mapping and cropping.

[Software guide](BUILD.md#running-a-linear-layer) · [Source file map](BUILD.md#source-file-map) · [Benchmarks](BUILD.md#verification-and-synthesis) · [AWS F2](BUILD.md#aws-f2)

```sh
sudo apt-get install -y python3 iverilog yosys make
make host                         # Python tests and documentation examples
make array CORE=exact             # quick signed-pair sweep, no DMA
make demo                         # 2×3 by 3×2 through the processor
make test CORE=exact              # or direct, standard
make -j3 golden-all               # compare CPU-visible results, all cores
make profile CORE=direct          # includes input DMA and writeback
make diagnose                     # vary shape, buffers and memory delays
make accuracy                     # W4A8 arithmetic and rounding
make storage                      # isolated queues and DMA control
make compare-fast                 # all three cores, compute only
make compare                      # add Yosys area and depth, JOBS=1 to serialize
```

## Processor pipeline

Start at [rtl/processor/matrix_processor.sv](rtl/processor/matrix_processor.sv). It connects all 11 blocks inside the blue boundary. The [AWS adapter](fpga/aws/matrix_ports.svh) connects the CPU and host memory to its AXI ports. Only [matrix_multiply.sv](rtl/processor/matrix_multiply.sv) instantiates the execution stages in [rtl/compute/](rtl/compute/).

![matrix_processor.sv enclosing its 11 children, with the four compute stages nested inside matrix_multiply.sv](docs/diagrams/architecture.svg)

The processor runs one command at a time. Reads, computation and writes can overlap across tiles. A transfer occurs on a rising edge with both valid and ready high.

| Follow one job | What happens |
| --- | --- |
| [Schedule and buffer](docs/diagrams/buffers.svg) | START locks the descriptor. The scheduler reserves one slot on A, sends B to the same slot and advances to the next K block. Tagged read replies may interleave. Only the head pair can leave, once complete. |
| [Multiply](docs/diagrams/compute.svg) | The dispatcher saves the edge sizes and final flag on the first pair. Each issue broadcasts one A column and one B row. INT32 sums stay local through all K blocks. The result bypasses conversion or packs one row per clock. |
| [Write back](docs/diagrams/dma.svg) | On capture the default output slot clears padded lanes and saves valid lanes. An intermediate slot frees when both address and data are accepted. The writer advances C once per intermediate release and counts replies across tiles. After all replies succeed, the processor reads back the final 64 bytes before DONE. |
| [Two-tile trace](docs/diagrams/command.svg) | At clock 79 the FIFO captures C0 and the core takes the first pair for C1. All 16 C0 write beats overlap C1 issue. The job takes 170 BUSY clocks. |

For `17×35 × 35×33`, the six C tiles each consume three pairs with `valid_k = 16, 16, 3`. Only one lane of the bottom-right tile survives cropping. The processor fetches 18 pairs and writes six tiles. The default reads 6,912 bytes for 2,688 bytes of distinct padded inputs. [Optional A reuse](BUILD.md#shape-traffic-and-host-benchmarks) cuts this to 3,840 bytes. With three idle clocks between read beats, the direct core drops from 463 to 303 BUSY clocks. Ideal memory still takes 272.

## Sizing and performance

W4A8 gives activations eight signed bits and halves weight storage compared with INT8 weights. A 16×16 [broadcast array](docs/diagrams/dataflow.svg) shares 32 log encoders across 256 lanes. Lowering `ROWS` reuses lanes across row groups without changing the host layout.

The [direct-log W4A8 sweeps](BUILD.md#verification-and-synthesis) guided the buffer sizes.

| Resource | Default | Reason |
| --- | --- | --- |
| Input FIFO | 8 pairs, 3 KiB | Each pair is 256 B of A plus 128 B of B. With K=192 and 64 extra read clocks, four slots spent 18 clocks waiting for inputs. Eight eliminated the wait. |
| Read DMA | 16 live IDs | Enough for eight aligned pairs. Increasing to 32 left the same job at 357 clocks. |
| Output FIFO | 1 slot, 1 KiB | The separate 1 KiB accumulator can compute while the writer drains. One, two and four slots had identical job times in both output sweeps. |
| Write DMA | 24 bursts | Six aligned INT32 tiles generate 24 bursts. At 96 clocks of response delay, 24 matched 32 and used the same five-bit counter width as 16. |

### Simulated clocks

| W4A8 core | Issues per K | Compute only | One tile, INT32 | One tile, INT8 | Six tiles, INT32 | Generic cells |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| [Exact log](rtl/compute/log_exact.sv) | 2 | 133 | 164 | 168 | 476 | 174,710 |
| [Direct log](rtl/compute/log_direct.sv) | 1 | 70 | 101 | 105 | 272 | 231,271 |
| Standard multiply | 1 | 67 | 98 | 102 | 254 | 167,676 |

Timings are clocks at `ROWS=16`. One tile uses `16×64 × 64×16` and six use the rectangle above. Compute only measures the continuous-input INT32 core. Job columns measure [BUSY](tb/tb_matrix_processor.sv) with minimum-latency AXI responses, excluding host setup and polling. Packing adds 16 formatting clocks and saves 12 write beats for a single tile.

[Cycle and generic-cell snapshots](bench/compare_w4a8.csv) come from Icarus 11 and Yosys 0.23 via `make compare` on the multiply wrapper. [FPGA estimates](BUILD.md#area-and-accuracy-experiments) below use early flattening and `synth_xilinx -family xcup`. They count primitives before packing and routing.

| W4A8 wrapper | LUTs | FFs | DSPs | Useful MACs/clock per 1,000 LUTs |
| --- | ---: | ---: | ---: | ---: |
| Exact log | 41,945 | 18,979 | 0 | 2.94 |
| Direct log | 52,003 | 24,210 | 0 | 4.50 |
| Standard | 25,592 | 16,417 | 256 | 9.56 |
| Standard, DSPs disabled | 45,858 | 16,417 | 0 | 5.33 |

**Where logs help.** The exact wrapper uses 8.5% fewer LUTs than the 256-lane fabric multiplier wrapper, but W4A8 needs two issues. At similar throughput an 8×16 fabric multiplier wrapper takes 131 clocks and 34,667 LUTs versus 133 clocks and 41,945 LUTs for exact. Standard wins this comparison. The LUT ratio ignores DSP cost and assumes equal clocks.

For each nonzero digit magnitude `x` in 1…8, exact computes `round(61 × log₂(x)) mod 64`. A six-bit sum addresses seven LUT6 outputs. The generator checks all 64 pairs for conflicting products. This wraparound works only on the checked domain. Zero and sign travel separately. [Worked example](BUILD.md#three-ways-to-multiply-117-by-7).

### Full processor comparison

Default exact W4A8, Icarus 11 and Yosys 0.23, including DMA and queues. [Reproduction and limits](BUILD.md#processor-simplification).

| RTL | LUT | FF | LUTRAM | BRAM | CARRY4 | DSP | BUSY, 17×35×33 ideal |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `6c087c8` | 54,455 | 28,701 | 230 | 0 | 3,892 | 12 | 476 |
| Single C pointer, bounded range products and snapshot clear | 46,376 | 28,573 | 226 | 0 | 3,885 | 12 | 476 |

The largest saving comes from clearing padded lanes in the snapshot registers. All 102 regression profiles retained their BUSY counts. Elapsed time at a routed clock remains unverified.

### Where time still goes

The direct-log rectangle fell from [867 clocks](https://github.com/advaitSurajVedant/matrixcompute/actions/runs/50898442254/job/157112407152) to [496](https://github.com/advaitSurajVedant/matrixcompute/actions/runs/50900038809/job/157117866988) with 64 extra read clocks and 96 extra write-response clocks. The array issued for 210 clocks with no operand or output stalls. The 224-clock difference from ideal memory is two read delays (initial fill and final readback) plus the last write delay. Extra FIFO slots cannot hide these endpoints.

- **Small M.** A single row uses 6.25% of the array. With 16 physical rows and K=N=16, one row and 16 rows both take 53 clocks. Smaller builds now skip wholly padded row groups. For M=1, K=32, N=16 this cuts the one-row direct processor from 549 to 69 simulated clocks, matching the 16-row build.
- **Slow writes.** For one K=64 tile with three idle clocks between write beats, INT8 takes 114 clocks versus 146 for INT32. With ideal writes INT32 wins by four clocks.
- **Accuracy.** Exact log splits INT8 into two signed digits. Direct log changes 934 of 4,096 signed W4A8 products. Its worst absolute dot-product error before packing is `3 × K`. Cancellation can turn an exact zero into 64 at K=192. Use [the golden model](BUILD.md#golden-model) to separate arithmetic error from packing or DMA errors.
