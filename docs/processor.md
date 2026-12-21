# Matrix processor interface

[Architecture diagrams](architecture.md) · [CPU sequence](architecture.md#cpu-sequence) · [Scheduler states](architecture.md#scheduler-states)

## One command per layer

`MATMUL(A_addr, B_addr, C_addr, M, N, K, wide)` describes activations
`A[M,K]`, weights `B[K,N]` and outputs `C[M,N]`. K is shared by both
inputs. Transpose weights stored as `[N,K]` before packing them. Each
dimension is an independent, positive 32-bit element count. Actual jobs
must fit in mapped DMA buffers and the 64-bit byte address space.

For a batch of 17 inputs with 35 features and 33 output channels, set
`M=17, N=33, K=35`. A is 17×35, B is 35×33, and C is 17×33. The frontend
visits 2×3 output tiles. Each output uses 3 input pairs, for 18 pair
handshakes in all. The fixed tile size places no divisibility requirement
on a layer. A batch of one uses the same interface.

| Buffer | 16×16 tiles | INT4 bytes |
| --- | ---: | ---: |
| A | 2×3 | 768 |
| B | 3×3 | 1,152 |
| C | 2×3 | 768 |

[See the 18 pairs and their memory traffic](architecture.md#tile-flow).

The same wide C requires 6,144 bytes. To run a following 33-to-12 layer
with compatible quantization, use the packed C address as the new A
address and set `M=17, N=12, K=33`. The next output must have its own
destination. Synchronize memory between jobs.

## Implement the multiply stage

[View the ready/valid timing for the first C tile](architecture.md#handshake-timing).

Edit [matrix_multiply.sv](../rtl/matrix_multiply.sv). Keep `present` high
when a working core is installed. All transfers occur on rising clock edges.
Synchronous active-high `rst` clears the core at reset, on a new command,
and when a DMA error aborts a job.

1. Accept one complete A/B tile pair when `in_valid && in_ready`. You may
   stall for any number of cycles. Inputs remain stable during a stall.
2. On `first_k`, start a fresh output tile. For each pair, include its
   contribution to that tile. On `last_k`, finish the reduction. Both
   flags are set for a single pair. Advance only on an accepted pair.
3. Return one C tile using `out_valid`. Keep it stable until `out_ready`.
   Input acceptance must work independently of `out_ready`. The scheduler
   raises it after the final pair has been accepted.
4. The frontend captures C and writes every beat before starting another
   output tile. Only one output reduction is active at a time.

For the first output tile of the example, the inputs are as follows.

| Accepted pair | A tile | B tile | first_k | last_k |
| ---: | --- | --- | ---: | ---: |
| 0 | A[0,0] | B[0,0] | 1 | 0 |
| 1 | A[0,1] | B[1,0] | 0 | 0 |
| 2 | A[0,2] | B[2,0] | 0 | 1 |

Each index here counts whole 16×16 tiles. The next output starts
with A[0,0] and B[0,1]. You choose how many multipliers operate in parallel,
how many cycles each pair takes, and how to accumulate, scale and round.

## Data layout

Tiles are stored in row-major order with row-major elements inside each
tile. The host pads inputs with signed zero on the bottom and right.
The output buffer zeros those lanes on writeback. Tile `[r,c]` starts at
`base + (r * ceil(columns/16) + c) * bytes_per_tile`.

- Set `ELEM_BITS` on `matrix_processor` at synthesis. The default is 4
  and the other supported build is 8. A and B share the same precision.
- A 4-bit input tile occupies 128 bytes, or two 512-bit AXI transfers.
  Every nibble is signed two's complement from −8 to 7. The first element
  occupies the low nibble. For example, `[-8, 7, -1, 0]` packs to `78 0f` in hex.
- For tile element `(r,c)`, lane `i = 16*r + c`. Read
  `$signed(a_tile[i*ELEM_BITS +: ELEM_BITS])` and use the same layout for B.
  The C port always has 256 lanes of 32 bits, with lane i at `c_tile[i*32 +: 32]`.
- When `wide_out=0`, the core must provide the desired quantized values.
  The packer copies the low `ELEM_BITS` of each lane. It performs no
  rounding, clipping or rescaling. Passing an unscaled accumulator here
  would wrap it. For `wide_out=1`, all 32 bits are stored little-endian.
  Choose sufficient accumulator width for K and define overflow behavior
  in the core. A 32-bit output alone cannot guarantee an exact dot product
  for every possible K.

## AXI4-Lite registers

Use aligned, ordered 32-bit MMIO. There is one job slot. Write all
arguments first, then START. Configuration is locked while BUSY. A
write to an invalid or locked register returns AXI SLVERR. Reads of
STATUS never clear it.

| Offset | Register | Access | Meaning |
| --- | --- | --- | --- |
| 0x00 | CONTROL | W | Bit 0 START clears old status. Bit 1 ACK alone clears status. |
| 0x04 | STATUS | R | Bit 0 BUSY, 1 DONE, 2 ERROR, 3 PRESENT, 7–4 fault code |
| 0x08, 0x0c | A | RW | Low and high halves of the A address |
| 0x10, 0x14 | B | RW | Low and high halves of the B address |
| 0x18, 0x1c | C | RW | Low and high halves of the C address |
| 0x20, 0x24, 0x28 | M, N, K | RW | Logical dimensions before padding |
| 0x2c | FLAGS | RW | Bit 0 selects wide output, default 0 |
| 0x30 | FORMAT | R | Bits 15–8 tile side, 7–0 operand bits. Default 0x1004 |

| Fault | Meaning |
| ---: | --- |
| 1 | Multiply stage absent. No memory requests issued. |
| 2 | A dimension is zero |
| 3 | A base address lacks 64-byte alignment |
| 4 | Address wraps or C overlaps A or B |
| 5 | Operand or final read failed |
| 6 | Result write failed |

## Host sequence

[host/matrix.py](../host/matrix.py) takes ordered register callbacks.
The example assumes an installed core, a single submitting thread, and
a platform driver that supplies DMA addresses and synchronization.

```python
from host.matrix import buffer_sizes, pack_input, submit, wait, unpack_output

m, n, k = 17, 33, 35
a_size, b_size, c_size = buffer_sizes(m, n, k)
a_bytes = pack_input(activations, m, k)
b_bytes = pack_input(weights, k, n)
# Copy both inputs into mapped buffers and make them device-visible.
submit(read32, write32, a_addr, b_addr, c_addr, m, n, k)
wait(read32, timeout_s=60)
# Synchronize the output mapping and read c_size bytes into c_bytes.
values = unpack_output(c_bytes, m, n)
```

For wide output, pass `wide=True` to `buffer_sizes`, `submit` and
`unpack_output`. Pass `bits=8` consistently for an INT8 hardware build.

## Memory and deployment boundary

The AXI4 requester issues a single aligned 64-byte transfer at a time.
Each buffer needs a contiguous device-visible address range. A and B
may share storage. C must be readable and writable. After the last
write response the scheduler reads the final C beat before reporting
DONE. Use an ordered path, verify ordering on the target, and apply the
driver's DMA synchronization rules. Keep buffers mapped on a timeout
or fault until the platform has drained outstanding traffic. Failed
jobs may leave partial output. Reset the interface and its peer together.

For [AWS F2](https://awsdocs-fpga-f2.readthedocs-hosted.com/latest/hdk/docs/AWS-Shell-Interface-Specification.html),
connect the register slave to OCL and the requester to PCIM through
a platform wrapper handling reset, sidebands and address mapping.
A process pointer is insufficient. The current design reads each
required operand pair from AXI. It has two on-chip input banks and
one output buffer. It does not cache full matrices in HBM or DDR.
A production implementation can change the memory subsystem behind
the same tile handshake.

## Verification

`python3 run.py sim --bench processor` links the test-only echo module
in place of the empty stage. Avoid compiling both definitions together.
The bench checks each accepted pair, masks, AXI responses, ordering and
error recovery. `--bench empty` checks the absent-core behavior.
Replace the empty test with numerical tests when implementing the core.
The frontend synthesis target deliberately black-boxes the multiplier.
Remove that step in `run.py` when measuring the complete implementation.
