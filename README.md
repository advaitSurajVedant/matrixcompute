# LogMatrix

LogMatrix is an ASIC-oriented experiment in approximate signed multiplication.
It has three synthesis entry points. Use the first one to investigate the
post-log datapath by itself.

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
then runs both testbenches. Set `$env:MSYS2_ROOT` first if MSYS2 lives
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
| `python run.py compile` | Compile both SystemVerilog testbenches into `build/` |
| `python run.py sim --bench product` | Compile and simulate only the multiplier and encoder |
| `python run.py sim --bench tile` | Compile and simulate the P=2 matrix tile |
| `python run.py test` | Run the model and both RTL simulations, failing if a required tool is missing |
| `python run.py synth --top log8_product` | Synthesize the pre-encoded lane with generic Yosys cells |
| `python run.py synth --top int8_log_product` | Include the cost of both encoders |
| `python run.py fpga --p 4` | Map the tile to UltraScale+ primitives in Yosys |

The default synthesis top is `log8_tile` with `P=4`. The `--p` flag changes
the physical tile at synthesis. The simulation benches choose their own
parameters. Synthesis emits logs plus JSON and Verilog netlists in `build/`. Generic cell
counts are only a first comparison. For ASIC area and timing, map both the
log multiplier and an ordinary multiplier to the same standard-cell library
with matching constraints, accuracy requirements and throughput.

## FPGA test path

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

- [Product testbench](tb/tb_log8_product.sv) checks all 65,536 raw log byte
  pairs and all 65,536 signed INT8 pairs, with bubbles and reset in flight.
- [Tile testbench](tb/tb_log8_tile.sv) checks signed data, packing, lengths
  1, 2, 3 and 4096, invalid lengths, reset during drain and input gaps.
- [Python checks](model/check_log8.py) compare tiled computation with independent
  dot products across 32 combinations of matrix and tile sizes. These checks
  do not simulate a clock.
- [GitHub Actions](.github/workflows/rtl.yml) runs the model, both RTL tests
  and small synthesis checks when pushed to main, on pull requests or on demand.

See [bit-level design and next steps](docs/design.md) for the interface
contract and [SSH setup](docs/ssh.md) for GitHub and EC2 access.
The host driver, PCIM interface, memory controller, full-matrix scheduler
and AWS FPGA image flow remain outside this initial compute repository.
