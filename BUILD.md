# Verification and F2

Run commands at the repository root. Python 3.9+, Icarus and Yosys cover the open-source tests.

```sh
make demo CORE=direct
make profile CORE=exact           # full command with ideal AXI responses
make test CORE=standard ROWS=4
python3 bench/compare.py --sim-only --m 17 --k 35 --n 33
python3 bench/compare.py --liberty /path/to/cells.lib
make uvm CORE=exact               # Xcelium
make synth TOP=matrix_processor
make fpga TOP=matrix_array ROWS=1
vivado -mode batch -source fpga/compare.tcl -tclargs exact 16 4.0
```

The CSV in `build/bench/` reports tile-interface clocks and relative Frobenius error against integer math. Generic cells and combinational levels are estimates. Use the same Liberty library for ASIC cell area, or compare routed Vivado utilization and timing in `build/vivado/`. To change the time limits, set `SIM_TIMEOUT` or `SYNTH_TIMEOUT` in seconds.

## AWS F2

Use an [AWS F2 HDK checkout](https://github.com/aws/aws-fpga/tree/f2) with the matching Vivado tools. Source its `hdk_setup.sh`, return to this repository and run

```sh
CL_DIR=$(python3 fpga/aws/stage.py --core exact) && export CL_DIR
make -C "$CL_DIR/verif/scripts" "$(basename "$CL_DIR")_base_test" XSIM=1
(cd "$CL_DIR/build/scripts" && ./aws_build_dcp_from_cl.py -c "$(basename "$CL_DIR")")
```

Create and load the AFI using the [AWS build flow](https://github.com/aws/aws-fpga/blob/f2/hdk/README.md). On the F2 host, set up the current F2 SDK and enable AppPF bus mastering. The demo requires access to physical page numbers and permission to lock memory.

```sh
sudo python3 -m fpga.aws.demo --slot 0
```

The demo writes addresses and dimensions through OCL BAR0. PCIM reads A and B and writes C in one pinned 4 KiB host page. Expect `[[10, -28], [19, -64]]`. Keep the process and mapping alive through completion. Larger jobs require appropriate DMA mappings.

The host helpers now default to INT8 A and INT4 B. Set both widths explicitly for other builds. Use `host.matrix.prepare(a, b)` for rectangular lists. Packed output rounds a power-of-two shift away from zero on ties and saturates to A's width. Use `wide=True` for INT32. Maximum safe K is `2147483647 >> (A_BITS + B_BITS - 2)`.
