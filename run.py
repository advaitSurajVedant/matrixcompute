"""Build the matrix processor frontend or the standalone Log8 experiments."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parent
PRODUCT = "rtl/legacy/log8_product.sv"
TILE = "rtl/legacy/log8_tile.sv"
FRONTEND = ["rtl/processor/matrix_regs.sv", "rtl/processor/matrix_axi.sv", "rtl/processor/matrix_inputs.sv",
            "rtl/processor/matrix_output.sv",
            "rtl/processor/matrix_scheduler.sv", "rtl/processor/matrix_processor.sv"]
SHELL = "rtl/processor/matrix_multiply.sv"
BENCHES = {
    "product": ("tb_log8_product", [PRODUCT]),
    "tile": ("tb_log8_tile", [PRODUCT, TILE]),
    "regs": ("tb_matrix_regs", ["rtl/processor/matrix_regs.sv"]),
    "processor": ("tb_matrix_processor", FRONTEND + ["tb/matrix_multiply_mock.sv"]),
    "empty": ("tb_matrix_processor", FRONTEND + [SHELL]),
}
TOPS = ("log8_product", "int8_log_product", "log8_tile", "matrix_processor")

# Also discover a MINGW64 installation from plain Windows PowerShell.
if os.name == "nt":
    mingw = Path(os.environ.get("MSYS2_ROOT", r"C:\msys64")) / "mingw64" / "bin"
    if mingw.is_dir():
        os.environ["PATH"] = os.environ.get("PATH", "") + os.pathsep + str(mingw)


def run(*cmd):
    print("+", *cmd, flush=True)
    subprocess.run(cmd, cwd=ROOT, check=True)


def need(*names):
    missing = [name for name in names if not shutil.which(name)]
    if missing:
        print("Missing tools: " + ", ".join(missing), file=sys.stderr)
        if os.name == "nt":
            print(r"On Windows see scripts\setup-msys2.cmd and README.md.", file=sys.stderr)
        else:
            print("Debian/Ubuntu: sudo apt install iverilog yosys", file=sys.stderr)
        raise SystemExit(2)


def simulate(selection, compile_only):
    need("iverilog")
    if not compile_only:
        need("vvp")
    for name, (tb, files) in BENCHES.items():
        if selection not in (name, "all"):
            continue
        # Run the same fixture against both legal hardware builds.
        for bits in ((4, 8) if name in ("regs", "processor") else (None,)):
            params = [f"-P{tb}.ELEM_BITS={bits}"] if bits else []
            suffix = f"_int{bits}" if bits else ""
            binary = f"build/{name}{suffix}.vvp"
            run("iverilog", "-g2012", "-Wall", "-s", tb, *params, "-o", binary,
                *files, "tb/" + tb + ".sv")
            if not compile_only:
                args = ["+empty"] if name == "empty" else []
                run("vvp", binary, *args)


def synth(top, lanes, fpga):
    need("yosys")
    tag = top + ("_p" + str(lanes) if top == "log8_tile" else "")
    tag += "_xcup" if fpga else "_generic"
    files = PRODUCT
    commands = []
    if top == "matrix_processor":
        files = " ".join(FRONTEND + [SHELL])
        # Keep the whole control/data path when the empty shell ties present low.
        commands.append("blackbox matrix_multiply")
    elif top == "log8_tile":
        files += " " + TILE
        commands.append("chparam -set P " + str(lanes) + " " + top)
    commands.insert(0, "read_verilog -sv " + files)
    commands.append("hierarchy -check -top " + top)
    if fpga:
        commands.append("synth_xilinx -family xcup -noiopad -noclkbuf -top " + top)
    else:
        commands.append("synth -top " + top)
    commands.extend(["check -assert", "stat", "write_json build/" + tag + ".json",
                     "write_verilog -noattr build/" + tag + ".v"])
    run("yosys", "-l", "build/" + tag + ".log", "-p", "; ".join(commands))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", nargs="?", default="test",
                        choices=["doctor", "model", "compile", "sim", "test", "synth", "fpga"])
    parser.add_argument("--bench", choices=["all", *BENCHES], default="all",
                        help="testbench selection for compile, sim and test")
    parser.add_argument("--top", choices=TOPS, default="log8_tile", help="synthesis top")
    parser.add_argument("--p", type=int, default=4, help="tile side for synthesis")
    args = parser.parse_args()
    if args.p < 1:
        parser.error("--p must be positive")
    if args.action == "doctor":
        print("Python:", sys.executable)
        for name in ("iverilog", "vvp", "yosys"):
            print(name + ":", shutil.which(name) or "missing")
        return
    (ROOT / "build").mkdir(exist_ok=True)
    if args.action == "test":
        run(sys.executable, "-m", "unittest", "discover", "-s", "host")
    if args.action in ("model", "test"):
        run(sys.executable, "model/check_log8.py")
    if args.action in ("compile", "sim", "test"):
        simulate(args.bench, args.action == "compile")
    if args.action in ("synth", "fpga"):
        synth(args.top, args.p, args.action == "fpga")
    print("PASS:", args.action)


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as failure:
        sys.exit(failure.returncode)
