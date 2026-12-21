"""Build a selected processor, run its regressions, or synthesize the datapath."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parent
CORES = {"exact": 0, "direct": 1, "standard": 2}
COMPUTE = sorted(p.relative_to(ROOT).as_posix() for p in (ROOT / "rtl/compute").glob("*.sv"))
MULTIPLY = COMPUTE + ["rtl/processor/matrix_multiply.sv"]
PROCESSOR = COMPUTE + sorted(p.relative_to(ROOT).as_posix() for p in (ROOT / "rtl/processor").glob("*.sv"))
LEGACY = ["rtl/legacy/log8_product.sv"]
TILE = LEGACY + ["rtl/legacy/log8_tile.sv"]
BENCHES = {
    "regs": ("tb_matrix_regs", ["rtl/processor/matrix_regs.sv"]),
    "array": ("tb_matrix_array", COMPUTE),
    "processor": ("tb_matrix_processor", PROCESSOR),
    "product": ("tb_log8_product", LEGACY),
    "tile": ("tb_log8_tile", TILE),
}
TOPS = {
    "matrix_processor": PROCESSOR,
    "matrix_multiply": MULTIPLY,
    "matrix_array": COMPUTE,
    "log8_product": LEGACY,
    "int8_log_product": LEGACY,
    "log8_tile": TILE,
}

# Also discover MSYS2 from PowerShell.
if os.name == "nt":
    mingw = Path(os.environ.get("MSYS2_ROOT", r"C:\msys64")) / "mingw64" / "bin"
    if mingw.is_dir():
        os.environ["PATH"] = os.environ.get("PATH", "") + os.pathsep + str(mingw)


def run(*cmd):
    print("+", *cmd, flush=True)
    start = time.monotonic()
    timeout = int(os.environ.get("SIM_TIMEOUT", 90)) if cmd[0] == "vvp" else None
    try:
        subprocess.run(cmd, cwd=ROOT, check=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        sys.exit(f"{cmd[2]} exceeded {timeout}s. Override with SIM_TIMEOUT=180.")
    print(f"  {time.monotonic()-start:.2f}s", flush=True)


def need(*names):
    missing = [name for name in names if not shutil.which(name)]
    if missing:
        print("Missing tools: " + ", ".join(missing), file=sys.stderr)
        if os.name == "nt":
            print(r"On Windows see scripts\setup-msys2.cmd and README.md.", file=sys.stderr)
        else:
            print("Debian/Ubuntu: sudo apt install iverilog yosys", file=sys.stderr)
        raise SystemExit(2)



def parameters(args):
    return dict(A_BITS=args.a_bits, B_BITS=args.b_bits, CORE=CORES[args.core], ROWS=args.rows)


def simulate(args):
    need("iverilog")
    if args.action != "compile":
        need("vvp")
    for name, (top, files) in BENCHES.items():
        if args.bench not in ("all", name):
            continue
        config = {}
        if name == "regs":
            config = dict(ELEM_BITS=args.a_bits)
        elif name in ("array", "processor"):
            config = parameters(args)
            if name == "array":
                del config["ROWS"]
        params = [f"-P{top}.{k}={v}" for k, v in config.items()]
        tag = "_".join([name, *map(str, config.values())])
        binary = f"build/{tag}.vvp"
        run("iverilog", "-g2012", "-Wall", "-s", top, *params, "-o", binary,
            *files, f"tb/{top}.sv")
        if args.action != "compile":
            run("vvp", "-n", binary, *(["+demo"] if args.action == "demo" else []))


def synth(args):
    need("yosys")
    top = args.top
    config = parameters(args) if top.startswith("matrix_") else {}
    if top == "log8_tile":
        config["P"] = args.p
    tag = "_".join([top, *map(str, config.values()), args.action])
    commands = ["read_verilog -sv " + " ".join(TOPS[top])]
    if config:
        settings = " ".join(f"-set {k} {v}" for k, v in config.items())
        commands.append(f"chparam {settings} {top}")
    if args.action == "fpga":
        commands.append(f"synth_xilinx -family xcup -noiopad -noclkbuf -top {top}")
    else:
        commands.append(f"synth -top {top}")
    commands += ["check -assert", "stat", f"write_json build/{tag}.json",
                 f"write_verilog -noattr build/{tag}.v"]
    log = ROOT / "build" / (tag + ".log")
    try:
        run("yosys", "-q", "-l", str(log), "-p", "; ".join(commands))
    except subprocess.CalledProcessError:
        if log.is_file():
            print("\n".join(log.read_text(errors="replace").splitlines()[-25:]))
        raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", nargs="?", default="test",
                        choices=["doctor", "model", "compile", "sim", "demo", "test", "synth", "fpga"])
    parser.add_argument("--bench", choices=["all", *BENCHES], default="all")
    parser.add_argument("--top", choices=list(TOPS), default="matrix_processor")
    parser.add_argument("--core", choices=list(CORES), default="exact")
    parser.add_argument("--a-bits", type=int, choices=[4, 8], default=8)
    parser.add_argument("--b-bits", type=int, choices=[4, 8], default=4)
    parser.add_argument("--rows", type=int, choices=[1, 2, 4, 8, 16], default=16)
    parser.add_argument("--p", type=int, help="legacy log8_tile side")
    args = parser.parse_args()
    if args.p is not None:
        if args.p < 1:
            parser.error("--p must be positive")
        args.top = "log8_tile"
    else:
        args.p = 4
    if args.action == "doctor":
        for name in ("iverilog", "vvp", "yosys"):
            print(name, shutil.which(name) or "missing")
        return
    (ROOT / "build").mkdir(exist_ok=True)
    if args.action == "test":
        run(sys.executable, "-m", "unittest", "discover", "-s", "host")
    if args.action in ("model", "test"):
        run(sys.executable, "scripts/gen_log_tables.py", "--check")
        run(sys.executable, "model/check_log8.py")
    if args.action == "demo":
        if (args.a_bits, args.b_bits) != (8, 4):
            parser.error("The F2 demo uses A_BITS=8 B_BITS=4")
        args.bench = "processor"
    if args.action in ("compile", "sim", "test", "demo"):
        simulate(args)
    if args.action in ("synth", "fpga"):
        synth(args)
    print("PASS", args.action)


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as failure:
        sys.exit(failure.returncode)
