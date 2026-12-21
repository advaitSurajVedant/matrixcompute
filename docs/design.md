# Datapath and tile contract

## Post-log multiplier

The default numeric experiment takes signed INT8 operands. Each input log
byte contains the input sign in bit 7 and an unsigned magnitude code
`q = round(16 * log2(abs(x)))` in bits 6 through 0. Four fractional bits
give 16 levels per octave. The byte `0x7f` encodes zero. Other magnitude
codes above 112 are treated as zero as well. In this format `0x00` means
+1. Use `0x7f` for padding. An unsigned magnitude of 128 handles -128.

For real-valued tensors, quantize to signed INT8 with known external scales
first. If the real inputs are approximately `sA * a` and `sB * b`, the
output scale is `sA * sB` for tensor-wide scales. Range selection and
clipping belong in the harness. The current log format cannot directly
encode fractional real magnitudes below one.

| Stage | Bits | Operation |
| --- | --- | --- |
| 1 | 7 + 7 into 8 | Zero-extend qA and qB, add, XOR the signs, check zero |
| 2 | 4 integer, 4 fractional | Split sum into E and F, read a 16 by 15 bit ROM and form 14 - E |
| 3 | 16 | Variable right shift, keep a guard bit, round, restore the sign, force zero if necessary |

`log8_product` accepts a pair every rising edge with `in_valid=1`.
If sampled at edge t, the product is available just after edge t+2.
`int8_log_product` registers two input encoders, so its result appears
after edge t+3. Synchronous active-high reset flushes pending valid bits.
The receiver must consume every valid result.

For `q = 16*E + F`, the magnitude is `2^E * 2^(F/16)`. The ROM stores
`floor(16384 * 2^(F/16))`. A right shift by `14-E` places the binary point
at the integer boundary. Append a zero to the ROM output before the shift
to preserve the first discarded bit. That bit determines rounding. The
reachable maximum is E=14 with F=0, and the shifted value is exact there.
For all lower exponents, truncating the ROM entry preserves the guard bit.
The hardware needs a table and a barrel shifter. No general exponentiation
or floating-point log unit sits inside the product lane.

For positive products add the guard bit to the integer magnitude.
For negative products complement the integer and add one minus the guard
bit. Both cases share one XOR bank and one carry chain.

### Worked example

| Operation | Value for -10 times 10 |
| --- | --- |
| Encode | `0xB5` and `0x35`, both q=53 |
| Add magnitude codes | 106 = `0110_1010`, E=6, F=10 |
| Look up F=10 | 25,267 = `0x62B3` |
| Shift with guard | `(25267 << 1) >> 8` = 197 |
| Round | integer 98, guard 1, rounded magnitude 99 |
| Restore sign | -99 = `0xFF9D` in 16-bit two's complement |
| Exact integer result | -100 |

Across all signed INT8 pairs, the model gives a 1.3944% mean absolute
percentage error over the 65,025 nonzero products and a 5.5556% maximum.
This is a uniform exhaustive scalar test. Cancellation in matrix dot
products can amplify relative errors. Report absolute and normalized
matrix error separately when comparing AI workloads.

For a smaller critical path, also evaluate a direct 225-entry table of
rounded product magnitudes indexed by the unsigned sum. It uses 3,375 raw
bits versus 240 for the fractional ROM and can remove the variable shift.
Synthesis decides how the tables actually map to gates.

## Matrix mapping

Elementwise multiplication consumes one pair per result and is naturally
a stream of independent lanes. Ordinary matrix multiplication reuses both
operands. A P by P tile consumes P elements from a column of A and P from
a row of B per issue cycle. It generates P squared products for that k.
The stationary accumulators hold one output per lane.

The current tile broadcasts inputs across rows and columns. A systolic
version would send A right and B down through registers, delaying row i
and column j by i and j cycles to align matching k values. Both versions
reuse inputs. Systolic routing limits fanout at the cost of alignment and
up to `2*(P-1)` cycles of wavefront delay per isolated tile. Compare both
after physical synthesis as P grows.

### Runtime vs synthesis parameters

- Choose P at synthesis. Start at 4, then compare 8 and 16. A 16 by 16
  array can issue 256 products using 32 bytes of local input per cycle.
- Set n once per output tile. For square N by N matrices, n equals N.
  Default MAX_N=4096 requires 13 bits for an inclusive length. Values
  0 and 4097 through 8191 raise error. Reject larger host integers before
  narrowing them onto this bus.
- The harness issues `ceil(N/P)^2` tiles. For N=256 and P=16 this is 256
  tile launches with 256 beats each. Only P squared outputs live in the
  compute tile. N never determines the physical multiplier count.
- An inclusive cap bounds the work per launch and counter widths. The
  largest possible summed magnitude is `4096 * 16384 = 2^26`. Signed
  28 bits suffice. The 32-bit registers give a convenient host format.
- Validate N=1, P-1, P, P+1, 64, 256 and 4096. An N=4096 full square
  benchmark contains 68,719,476,736 products. The RTL boundary test uses
  one tile at the maximum depth to keep simulation short.

### Driving the tile

1. Pulse `rst` for a rising edge. When idle, pulse `start` with a legal
   `n`. No vector is accepted on the launch edge. Starts while busy are ignored.
2. For each k pack `A[row_base+i,k]` at bit offset 8*i of `a_col` and
   `B[k,col_base+j]` at offset 8*j of `b_row`. Both vectors are log bytes.
   Advance k only on `in_valid && in_ready` at a rising edge.
3. After the last accepted beat the tile stops accepting input and drains.
   With no stalls, a launch on edge 0 gives valid output just after edge n+3.
4. Capture `c_tile` when `out_valid` pulses. The signed word at bit offset
   `32*(i*P+j)` is C[row_base+i,col_base+j]. Ignore padded lanes. There
   is no output backpressure, so the caller must reserve output space.
5. Repeat with the next tile base. A reset aborts an in-flight tile.

## Development order

1. Run the two RTL regressions and synthesize the standalone multiplier.
2. Compare pre-encoded and ordinary signed multipliers at equal issue rate,
   including encoder cost where reuse is low. Vary log precision before
   committing to ASIC area and error targets.
3. Sweep P and use post-route timing to decide when broadcast fanout
   justifies a systolic implementation. Stage tile outputs into local SRAM
   before enlarging the external interface.
4. Add buffered tile reads and writes, then wrap the core in the AWS shell.
   OCL can carry a job address and doorbell. PCIM lets the FPGA fetch
   descriptors and read/write mapped host buffers. Keep the PCIe protocol
   and memory scheduling separate from arithmetic tests.

Further reading includes [ELMA](https://arxiv.org/abs/1811.01721),
[Gemmini](https://github.com/ucb-bar/gemmini) and
[the AWS F2 shell interfaces](https://github.com/aws/aws-fpga/blob/f2/hdk/docs/AWS_Shell_Interface_Specification.md).
