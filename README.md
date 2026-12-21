# MatrixCompute

One command computes `A[M,K] × B[K,N] → C[M,N]`. The CPU supplies buffer addresses and dimensions over AXI4-Lite. The processor fetches tiles over AXI4, accumulates across K and writes C back to memory.

![CPU, memory and processor data flow](docs/diagrams/architecture.svg)

## Design

Only the inner dimensions must match. For `17×35 × 35×33`, the scheduler makes six 16×16 output tiles. Each uses 16 + 16 + 3 valid K terms. The host returns the logical 17×33 result.

[Broadcast and systolic timing](docs/diagrams/dataflow.svg) shows when each lane starts. The array broadcasts one A column and one B row to stationary accumulators. The 16×16 build shares 32 input encoders across 256 lanes without a systolic fill delay. INT8 activations preserve more dynamic range, while INT4 weights halve weight traffic relative to INT8. One mixed tile pair occupies six 512-bit beats. INT32 accumulators preserve the dot product before optional rounding and saturation.

| Core | Arithmetic |
| --- | --- |
| `exact` | Split wide operands into signed parts. Five fractional log bits give exact products for magnitudes 1–8. |
| `direct` | Add full operand logs once with seven fractional bits, then reconstruct and round. |
| `standard` | Use signed integer multiplication as the reference. |

## Build and compare

```sh
sudo apt-get install -y python3 iverilog yosys make
make demo                         # CPU command and readback in simulation
make test CORE=exact              # or direct, standard
make compare-fast                 # all cores, simulation only
make compare                      # add Yosys area and depth estimates
```

Set `A_BITS=8 B_BITS=4 ROWS=16` at build time. Each operand supports 4 or 8 bits. The tile stays 16×16 for 1, 2, 4, 8 or 16 physical rows. The builds share [processor control](rtl/processor) and [compute interfaces](rtl/compute).

See [build and F2 commands](BUILD.md) for UVM, synthesis and board setup.
