# MatrixCompute

One CPU command describes `A[M,K] × B[K,N] → C[M,N]`. The FPGA frontend
fetches operand tiles, feeds a replaceable arithmetic pipeline, and writes
C to its destination. M, N and K can change with every layer. Inputs default
to packed signed INT4. Choose packed or INT32 results per command.

**Start in [matrix_multiply.sv](rtl/matrix_multiply.sv)** to build your
arithmetic pipeline. The empty stage reports `NO_CORE` and blocks DMA.
Simulation substitutes an echo stage that exercises the complete control
and memory path. The echo checks data movement only.

[![CPU and FPGA architecture showing AXI4-Lite control, AXI4 memory transfers, tile buffers and the empty multiplication stage](docs/diagrams/architecture.svg)](docs/architecture.md)

**[Follow one command through the processor](docs/architecture.md)** ·
[CPU sequence](docs/architecture.md#cpu-sequence) ·
[Tile flow](docs/architecture.md#tile-flow) ·
[Handshake timing](docs/architecture.md#handshake-timing) ·
[Scheduler states](docs/architecture.md#scheduler-states)

| File | Responsibility |
| --- | --- |
| [matrix_processor.sv](rtl/matrix_processor.sv) | Top level, bus connections and `ELEM_BITS` parameter |
| [matrix_regs.sv](rtl/matrix_regs.sv) | AXI4-Lite job registers and sticky completion |
| [matrix_scheduler.sv](rtl/matrix_scheduler.sv) | Validate the job, traverse M, N and K, and sequence memory requests |
| [matrix_axi.sv](rtl/matrix_axi.sv) | One 512-bit AXI4 read or write at a time |
| [matrix_inputs.sv](rtl/matrix_inputs.sv) | Buffer two pairs of complete 16×16 tiles |
| [matrix_output.sv](rtl/matrix_output.sv) | Mask edge padding, pack lanes and serialize the result |
| [host/matrix.py](host/matrix.py) | Pack signed data, submit a command, poll status and unpack C |

Read the [processor interface](docs/processor.md) for a worked rectangular
layer, the register map and the handshake timing. This is a portable RTL
frontend. A physical F2 deployment still needs a shell wrapper, DMA mappings
and platform validation.

## Run the processor tests

```bash
python3 -m unittest discover -s host -v
python3 run.py sim --bench regs
python3 run.py sim --bench processor
python3 run.py sim --bench empty
python3 run.py synth --top matrix_processor
```

The processor bench checks both the INT4 and INT8 builds. The empty bench
checks the production stub. The synthesis command treats the arithmetic
module as a black box so the tool retains the surrounding logic.

## Standalone LogMatrix experiments

The earlier log multiplier and tile have separate entry points and tests.
They remain available for arithmetic comparisons.

| Top | Inputs | Outputs | Where to start |
| --- | --- | --- | --- |
| `log8_product` | Two pre-encoded bytes | Signed 16-bit product | [Multiplier RTL](rtl/log8_product.sv) |
| `int8_log_product` | Two signed INT8 values | Signed 16-bit product | [Encoder and wrapper](rtl/log8_product.sv) |
| `log8_tile` | Two P-element log vectors per beat | P by P signed INT32 results | [Matrix tile](rtl/log8_tile.sv) |

The tile computes one block of ordinary matrix multiplication. The harness
selects output tiles and supplies data. For elementwise multiplication, drive
independent multiplier lanes directly. The tile and all AWS infrastructure
are optional for multiplier experiments.

## Quick start

Run in the repository root with Python 3.9 or newer. No Python packages are
required. The model reads both lookup tables from the RTL and checks them
against real arithmetic.

```powershell
python run.py doctor
python run.py model
```

### Windows with MSYS2 MINGW64

Run this once in a regular PowerShell window with network access.

```powershell
.\scripts\setup-msys2.cmd
```

The script uses the existing MSYS2 installation at `C:\msys64`, asks
pacman to install [Icarus Verilog](https://packages.msys2.org/packages/mingw-w64-x86_64-iverilog)
and [Yosys](https://packages.msys2.org/packages/mingw-w64-x86_64-yosys),
then runs the tests. Set `$env:MSYS2_ROOT` first if MSYS2 lives
elsewhere. If pacman reports stale mirrors or package indexes, follow the
[MSYS2 update procedure](https://www.msys2.org/docs/updating/) and rerun the script.
If the tools are already on PATH, skip setup and run `python run.py test`.

### Debian or Ubuntu

```bash
sudo apt-get update
sudo apt-get install -y python3 iverilog yosys make
make test
make synth P=4
```

### Commands

| Command | Result |
| --- | --- |
| `python run.py doctor` | Show the resolved Python, Icarus, VVP and Yosys binaries |
| `python run.py model` | Check LUT contents, exhaustive scalar inputs and tiled reference results |
| `python run.py compile` | Compile the SystemVerilog testbenches into `build/` |
| `python run.py sim --bench product` | Compile and simulate only the multiplier and encoder |
| `python run.py sim --bench tile` | Compile and simulate the P=2 matrix tile |
| `python run.py test` | Run the host, model and RTL tests, failing if a required tool is missing |
| `python run.py synth --top log8_product` | Synthesize the pre-encoded lane with generic Yosys cells |
| `python run.py synth --top int8_log_product` | Include the cost of both encoders |
| `python run.py fpga --p 4` | Map the tile to UltraScale+ primitives in Yosys |

The default synthesis top is `log8_tile` with `P=4`. The `--p` flag changes
the physical tile at synthesis. The simulation benches choose their own
parameters. Synthesis emits logs plus JSON and Verilog netlists in `build/`. Generic cell
counts are only a first comparison. For ASIC area and timing, map both the
log multiplier and an ordinary multiplier to the same standard-cell library
with matching constraints, accuracy requirements and throughput.

## LogMatrix FPGA test path

With Vivado configured in the shell, run this out-of-context synthesis
experiment for a 4 by 4 tile with a 4 ns target clock.

```bash
vivado -mode batch -source fpga/synth_ooc.tcl -tclargs 4 4.0
```

The script defaults to the [AWS F2 device](https://github.com/aws/aws-fpga-resources/blob/Vivado_2025.2-hdk/common/ip/cl_ip/cl_ip.xpr).
Pass a part name as the third argument to change it. Look in `build/vivado_p4/`
for the checkpoint, utilization and post-synthesis timing estimates. The
4 ns constraint is a target. Actual Fmax requires place and route.

## Verification scope

- [Processor testbench](tb/tb_matrix_processor.sv) checks both operand streams, edge tiles, DMA stalls, errors, reset and writeback.
- [Register testbench](tb/tb_matrix_regs.sv) checks channel ordering, byte enables and job protection.
- [Product testbench](tb/tb_log8_product.sv) checks all 65,536 raw log byte
  pairs and all 65,536 signed INT8 pairs, with bubbles and reset in flight.
- [Tile testbench](tb/tb_log8_tile.sv) checks signed data, packing, lengths
  1, 2, 3 and 4096, invalid lengths, reset during drain and input gaps.
- [Python checks](model/check_log8.py) compare tiled computation with independent
  dot products across 32 combinations of matrix and tile sizes. These checks
  do not simulate a clock.
- [GitHub Actions](.github/workflows/rtl.yml) runs the tests and synthesis checks
  on pushes to main and matrixcompute, on pull requests or on demand.

See [bit-level design and next steps](docs/design.md) for the LogMatrix
contract and [SSH setup](docs/ssh.md) for GitHub and EC2 access.
