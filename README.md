# MatrixCompute

One command computes `A[M,K] × B[K,N] → C[M,N]`. The CPU supplies buffer addresses and dimensions over AXI4-Lite. The processor fetches tiles over AXI4, accumulates across K and writes C back to memory.

![CPU, memory and processor data flow](docs/diagrams/architecture.svg)

## Design

16×16 tiles keep the memory layout fixed for rectangular jobs. INT8 activations preserve more dynamic range, while INT4 weights halve weight traffic relative to INT8. One mixed tile pair occupies six 512-bit beats. INT32 accumulators preserve the dot product before optional rounding and saturation.

| Core | Arithmetic |
| --- | --- |
| `exact` | Split wide operands into signed parts. Five fractional log bits give exact products for magnitudes 1–8. |
| `direct` | Add full operand logs once with seven fractional bits, then reconstruct and round. |
| `standard` | Use signed integer multiplication as the reference. |

## Build

```sh
sudo apt-get install -y python3 iverilog yosys make
make test
```

This checkpoint reorganizes the [processor RTL](rtl/processor). The three compute variants above are the design target. The existing processor simulation uses a test double until the arithmetic is connected.
