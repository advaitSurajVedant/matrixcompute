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

[Source file map](BUILD.md#source-file-map) · [Processor experiments](BUILD.md#verification-and-synthesis)

## Processor pipeline

Start at [rtl/processor/matrix_processor.sv](rtl/processor/matrix_processor.sv). It connects all 11 blocks inside the blue boundary. The [AWS adapter](fpga/aws/matrix_ports.svh) connects the CPU and host memory to its AXI ports. Only [matrix_multiply.sv](rtl/processor/matrix_multiply.sv) instantiates the execution stages in [rtl/compute/](rtl/compute/).

![matrix_processor.sv enclosing its 11 children, with the four compute stages nested inside matrix_multiply.sv](docs/diagrams/architecture.svg)

The processor runs one command at a time. Reads, computation and writes can overlap across tiles. A transfer occurs on a rising edge with both valid and ready high.

### Inside the stages

| Detail diagram | Data flow and RTL |
| --- | --- |
| [Scheduling and buffers](docs/diagrams/buffers.svg) | [Registers](rtl/processor/matrix_regs.sv) lock the command. After [validation](rtl/processor/matrix_descriptor.sv), the [address generator](rtl/processor/matrix_address.sv) visits C tiles in row-major order. It queues each pair of [source addresses](rtl/processor/matrix_scheduler.sv) and reserves one [input slot](rtl/processor/matrix_input_fifo.sv) on the same clock. |
| [Burst DMA](docs/diagrams/dma.svg) | [Reads](rtl/processor/matrix_read_dma.sv) fill A then B in order. [Writes](rtl/processor/matrix_write_dma.sv) release an [output slot](rtl/processor/matrix_output_fifo.sv) only on its last successful response. [Completion](rtl/processor/matrix_completion.sv) reads back the last 64 bytes of C once per job before DONE. |
| [Multiply and accumulate](docs/diagrams/compute.svg) | The [dispatcher](rtl/processor/matrix_dispatch.sv) claims C capacity on the first K block. [Issue](rtl/compute/tile_issue.sv) selects operands. The [array](rtl/compute/matrix_array.sv) broadcasts them. The [accumulator](rtl/compute/accumulator.sv) holds INT32 sums across K blocks until [formatting](rtl/compute/tile_result.sv). |
| [Two-tile timing](docs/diagrams/command.svg) | In the direct-log example, the first result is captured at clock 80. All 16 write beats for that result overlap issue for the second tile. |

For `17×35 × 35×33`, the six C tiles each consume three pairs with `valid_k = 16, 16, 3`. Only one lane of the bottom-right tile survives cropping. The processor fetches 18 pairs and writes six tiles. Without an operand cache, that means reading 6,912 bytes for 2,688 bytes of distinct padded inputs.

## Sizing and performance

W4A8 gives activations eight signed bits and halves weight storage compared with INT8 weights. A 16×16 [broadcast array](docs/diagrams/dataflow.svg) shares 32 log encoders across 256 lanes. Lowering `ROWS` reuses lanes across row groups without changing the host layout.

Eight input slots hold 3 KiB of W4A8 payload. Eight ready pairs cover 128 direct issue clocks when each has 16 valid K terms. Two 1 KiB output slots let one tile drain while the next is computed. These capacities exclude tags, the active pair and the core's 1 KiB accumulator.

| W4A8 core | Issues per K | Compute only | One tile, INT32 | One tile, INT8 | Six tiles, INT32 |
| --- | ---: | ---: | ---: | ---: | ---: |
| [Exact log](rtl/compute/log_exact.sv) | 2 | 133 | 165 | 169 | 482 |
| [Direct log](rtl/compute/log_direct.sv) | 1 | 70 | 102 | 106 | 278 |
| Standard multiply | 1 | 67 | 99 | 103 | 260 |

All values after the issue count are clocks at `ROWS=16`. One tile uses `16×64 × 64×16` and six use the rectangle above. Compute only measures the continuous-input INT32 core. Job columns measure [BUSY](tb/tb_matrix_processor.sv) with minimum-latency AXI responses, excluding host setup and polling. Packing adds 16 formatting clocks and saves 12 write beats for a single tile.

The [previous DMA](https://github.com/advaitSurajVedant/matrixcompute/tree/2e06bae9cefe86db05838ef90347867173aa994b) took 188 and 876 clocks for the two direct-log INT32 cases. With burst reads, a full pair takes six data beats. The array can issue 16 clocks of direct work per pair without waiting for the next one when memory keeps up.

With [64 extra read clocks and 96 extra write-response clocks](BUILD.md#verification-and-synthesis), the six-tile direct job takes 867 clocks. A build with both queues and both outstanding limits set to one takes 4,359. The default build spends 292 clocks waiting for an output slot. These are [simulated delays](https://github.com/advaitSurajVedant/matrixcompute/actions/runs/50895234034/job/157101403625), independent of the target board.

Exact splits INT8 A into two signed digits. Direct reconstructs one approximate product. Its worst absolute error over all 4,096 signed W4A8 pairs is 3, so the INT32 dot-product error is at most `3 × K` before output conversion.
