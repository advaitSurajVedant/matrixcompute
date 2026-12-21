# A matrix job from CPU to FPGA

[CPU sequence](#cpu-sequence) · [Tile flow](#tile-flow) · [Handshake timing](#handshake-timing) · [Scheduler states](#scheduler-states) · [Register map](processor.md#axi4-lite-registers)

The CPU describes an entire layer once. The FPGA chooses which blocks of A
and B to fetch, holds them until the multiply stage is ready, and writes
each completed C tile to the address supplied by the CPU.

![CPU control and DMA paths through the seven RTL modules](diagrams/architecture.svg)

Follow the **blue** arrows from [host/matrix.py](../host/matrix.py) to the
registers. Follow **teal** down the right side, across the bottom from
right to left, then back to memory. The CPU writes addresses and dimensions
through the registers. The FPGA moves matrix data through a separate port.

The [RTL top level](../rtl/matrix_processor.sv) exposes the two AXI ports.
The OCL and PCIM labels show the intended AWS F2 connections. The platform
wrapper and DMA mapping are external. Both tile buffers are inside
[matrix_scheduler](../rtl/matrix_scheduler.sv). The current path accesses
memory directly for each pair, with no HBM or DDR cache.

## CPU sequence

This is the success path with a core present. The
[simulation core](../tb/matrix_multiply_mock.sv) echoes the first A tile
so the testbench can check every transfer. The
[production shell](../rtl/matrix_multiply.sv) keeps `present` low.

![CPU programs the registers, polls while the FPGA transfers data, then reads C after the final fence](diagrams/cpu-sequence.svg)

The write response to START means the register transaction finished.
The CPU can do other work and later call `wait()`. DONE stays set until
ACK or the next START. If ERROR is set, discard partial results and
keep DMA mappings live until outstanding traffic has drained.
[Register offsets and fault codes](processor.md#axi4-lite-registers)

## Tile flow

The first [processor test](../tb/tb_matrix_processor.sv) uses
**17 × 35 activations** and **35 × 33 weights**. Each square in the grid
is one physical 16 × 16 tile. The three colors show how one row of A
tiles pairs with one column of B tiles to form the first output.
The equation shows the work the arithmetic stage will eventually do.

![The three K slices contributing to C at tile row zero and column zero, including edge padding and bus traffic](diagrams/tile-flow.svg)

The input matrices occupy 1,920 bytes together. The current loop rereads
A for each output column and B for each output row. This makes the input
traffic 4,608 bytes. Each [AXI request](../rtl/matrix_axi.sv) transfers
one 64-byte beat, and only one request can be outstanding.

| Result format | Operand reads | C writes | Final C read | Total transfers | Payload |
| --- | ---: | ---: | ---: | ---: | ---: |
| Packed INT4 | 72 | 12 | 1 | 85 | 5,440 bytes |
| Wide INT32 | 72 | 96 | 1 | 169 | 10,816 bytes |

These totals count AXI data beats. Register traffic and PCIe overhead
are excluded. With packed output the fence reads `C_addr + 704`,
the final 64 bytes of the 768-byte result.

## Handshake timing

The [two input banks](../rtl/matrix_inputs.sv) each store a complete pair
of 1,024-bit INT4 tiles. The loader fills a bank with two beats of A,
then two of B. Only after the last B beat can the core accept that pair.
When the core stalls, data and flags stay stable.

![Expected clock samples at the multiply boundary with transfers at edges 0, 221, 229 and 235](diagrams/handshake.svg)

The edge numbers follow the deliberate stalls in the
[echo test](../tb/matrix_multiply_mock.sv). A different core can take
any number of cycles. Accept inputs independently of `out_ready`.
The scheduler raises it only after the last pair has left the input queue.

At edge 235 the [output buffer](../rtl/matrix_output.sv) captures all
256 lanes of 32 bits. Edge 236 is an internal request to `matrix_axi`.
The AXI address and data channels can accept that write on separate clocks.
The packer zeros padding and selects the low four bits for packed INT4.
The core owns rounding, scaling and saturation.

## Scheduler states

The names match [matrix_scheduler.sv](../rtl/matrix_scheduler.sv).
Each request state holds until the AXI adapter accepts its request.
Each memory wait state holds until a response arrives. The diagram
shows successful responses.

```mermaid
flowchart TD
    IDLE -->|"Valid START"| GET_A
    GET_A -->|"Free bank and request accepted"| WAIT_A
    WAIT_A -->|"More A beats"| GET_A
    WAIT_A -->|"A complete"| GET_B
    GET_B -->|"Request accepted"| WAIT_B
    WAIT_B -->|"More B beats"| GET_B
    WAIT_B -->|"Next K pair"| GET_A
    WAIT_B -->|"Final pair queued"| WAIT_C
    WAIT_C -->|"Queue empty and C accepted"| PUT_C
    PUT_C -->|"Write accepted"| WAIT_WRITE
    WAIT_WRITE -->|"More C beats"| PUT_C
    WAIT_WRITE -->|"Next output tile"| GET_A
    WAIT_WRITE -->|"Last write acknowledged"| FENCE
    FENCE -->|"Read accepted"| WAIT_FENCE
    WAIT_FENCE -->|"Read succeeded, pulse done"| IDLE
```

Invalid dimensions, addresses or overlaps keep the scheduler in IDLE.
A failed memory response returns it to IDLE, flushes the input banks
and core, and reports a fault. The [register block](../rtl/matrix_regs.sv)
handles an absent core before any scheduler launch.
