#!/usr/bin/env bash
# Run the tile-level UVM test in a separate Xcelium build for each DUT configuration.
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
name=${1:-exact}
case "$name" in
    exact)  core=0 ;;
    direct) core=1 ;;
    standard) core=2 ;;
    *) echo "Usage: bash tb/uvm/run.sh [exact|direct|standard] [A_BITS] [B_BITS] [ROWS]" >&2; exit 2 ;;
esac
a=${2:-8}
b=${3:-4}
rows=${4:-16}
case "$a:$b" in
    4:4|8:4|4:8|8:8) ;;
    *) echo "Operand widths must be 4 or 8" >&2; exit 2 ;;
esac
case "$rows" in
    1|2|4|8|16) ;;
    *) echo "ROWS must divide 16" >&2; exit 2 ;;
esac

tb="$root/tb/uvm"
work="$root/build/uvm/${name}_a${a}_b${b}_r${rows}"
mkdir -p "$work"
cd "$work"
exec xrun -64bit -sv -uvm -timescale 1ns/1ps -top tb_matrix_uvm \
    -svseed "${SEED:-1}" "+TILES=${TILES:-12}" -coverage u -covoverwrite \
    "+define+MATRIX_CORE=$core" "+define+MATRIX_ROWS=$rows" \
    "+define+MATRIX_A_BITS=$a" "+define+MATRIX_B_BITS=$b" \
    "+incdir+$tb" "$root"/rtl/compute/*.sv "$root/rtl/processor/matrix_multiply.sv" \
    "$tb/matrix_cfg.sv" "$tb/matrix_if.sv" "$tb/matrix_uvm_pkg.sv" "$tb/tb_matrix_uvm.sv"
