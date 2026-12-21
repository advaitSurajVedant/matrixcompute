"""Build a selected processor, run its regressions, or synthesize the datapath."""
import argparse
import os
from pathlib import Path
import shutil
import tempfile
from bench.measure import timed_run
import sys

ROOT = Path(__file__).resolve().parent
CORES = {"exact": 0, "direct": 1, "standard": 2}
COMPUTE = sorted(p.relative_to(ROOT).as_posix() for p in (ROOT / "rtl/compute").glob("*.sv"))
MULTIPLY = COMPUTE + ["rtl/processor/matrix_multiply.sv"]
PROCESSOR = COMPUTE + sorted(p.relative_to(ROOT).as_posix() for p in (ROOT / "rtl/processor").glob("*.sv"))
BENCHES = {
    "regs": ("tb_matrix_regs", ["rtl/processor/matrix_regs.sv"]),
    "array": ("tb_matrix_array", COMPUTE),
    "processor": ("tb_matrix_processor", PROCESSOR),
}
TOPS = {
    "matrix_processor": PROCESSOR,
    "matrix_multiply": MULTIPLY,
    "matrix_array": COMPUTE,
}

# Also discover MSYS2 from PowerShell.
if os.name == "nt":
    mingw = Path(os.environ.get("MSYS2_ROOT", r"C:\msys64")) / "mingw64" / "bin"
    if mingw.is_dir():
        os.environ["PATH"] = os.environ.get("PATH", "") + os.pathsep + str(mingw)


def run(*cmd, cwd=ROOT):
    print("+", *cmd, flush=True)
    label, limit = {
        "iverilog": ("Icarus compile", 90),
        "vvp": ("RTL simulation", int(os.getenv("SIM_TIMEOUT", "90"))),
        "yosys": ("Yosys synthesis", int(os.getenv("SYNTH_TIMEOUT", "600"))),
    }.get(cmd[0], ("Python checks", 90))
    timed_run(label, cmd, cwd, limit)


def need(*names):
    missing = [name for name in names if not shutil.which(name)]
    if missing:
        print("Missing tools: " + ", ".join(missing), file=sys.stderr)
        if os.name == "nt":
            print(r"On Windows see scripts\setup-msys2.cmd and README.md.", file=sys.stderr)
        else:
            print("Debian/Ubuntu: sudo apt install iverilog yosys", file=sys.stderr)
        raise SystemExit(2)


def parameters(args, processor=False):
    config = dict(A_BITS=args.a_bits, B_BITS=args.b_bits, CORE=CORES[args.core], ROWS=args.rows)
    if processor:
        config.update(A_PANEL=args.a_panel, INPUT_DEPTH=args.input_depth, OUTPUT_DEPTH=args.output_depth,
                      MAX_READ_OUTSTANDING=args.read_limit, MAX_WRITE_OUTSTANDING=args.write_limit)
    return config


def simulate(args, folder):
    need("iverilog")
    if args.action != "compile":
        need("vvp")
    for name, (top, files) in BENCHES.items():
        if args.bench not in ("all", name):
            continue
        config = parameters(args, name == "processor")
        if name != "processor":
            del config["ROWS"]
        params = [f"-P{top}.{k}={v}" for k, v in config.items()]
        tag = "_".join([name, *map(str, config.values())])
        binary = folder / f"{tag}.vvp"
        run("iverilog", "-g2012", "-Wall", "-s", top, *params, "-o", binary,
            *files, f"tb/{top}.sv")
        if args.action != "compile":
            mode = ["+" + args.action] if args.action in ("demo", "profile") else []
            if args.action == "profile":
                mode.extend([f"+read_delay={args.read_delay}", f"+write_delay={args.write_delay}"])
                if args.trace:
                    mode.append("+trace")
            run("vvp", "-n", binary, *mode)


def golden_test(args):
    from bench import replay

    need("iverilog", "vvp")
    config = parameters(args, processor=True)
    top = "tb_matrix_replay"
    prefix = "golden_" + "_".join(map(str, config.values()))
    folder = Path(tempfile.mkdtemp(prefix=prefix + "_", dir=ROOT / "build"))
    expected = replay.prepare(folder, args)
    params = [f"-P{top}.{k}={v}" for k, v in config.items()]
    run("iverilog", "-g2012", "-Wall", "-s", top, *params, "-o", folder / "test.vvp",
        *PROCESSOR, f"tb/{top}.sv")
    stalls = [f"+stall_seed={args.seed}"] if args.extra_jobs else []
    run("vvp", "-n", "test.vvp", *stalls, cwd=folder)
    replay.check(folder, expected)


def synth(args):
    need("yosys")
    top = args.top
    config = parameters(args, top == "matrix_processor")
    tag = "_".join([top, *map(str, config.values()), args.action])
    commands = ["read_verilog -sv " + " ".join(TOPS[top])]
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
    except SystemExit:
        if log.is_file():
            print("\n".join(log.read_text(errors="replace").splitlines()[-25:]))
        raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", nargs="?", default="test",
                        choices=["doctor", "model", "golden", "compile", "sim", "demo", "profile", "test", "synth", "fpga"])
    parser.add_argument("--bench", choices=["all", *BENCHES], default="all")
    parser.add_argument("--top", choices=list(TOPS), default="matrix_processor")
    parser.add_argument("--core", choices=list(CORES), default="exact")
    parser.add_argument("--a-bits", type=int, choices=[4, 8], default=8)
    parser.add_argument("--b-bits", type=int, choices=[4, 8], default=4)
    parser.add_argument("--rows", type=int, choices=[1, 2, 4, 8, 16], default=16)
    parser.add_argument("--a-panel", type=int, choices=(0, 1), default=0)
    parser.add_argument("--input-depth", type=int, default=8)
    parser.add_argument("--output-depth", type=int, default=1)
    parser.add_argument("--read-limit", type=int, default=16)
    parser.add_argument("--write-limit", type=int, default=24)
    parser.add_argument("--read-delay", type=int, default=0, help="extra AR to R clocks in profile")
    parser.add_argument("--write-delay", type=int, default=0, help="extra write response clocks in profile")
    parser.add_argument("--trace", action="store_true", help="trace per-cycle activity in profile")
    parser.add_argument("--extra-jobs", type=int, default=0, help="additional randomized golden jobs")
    parser.add_argument("--seed", type=int, default=42, help="golden data and AXI stall seed")
    args = parser.parse_args()
    if args.extra_jobs < 0 or not 1 <= args.seed < 2**31 or (args.extra_jobs and args.action != "golden"):
        parser.error("Use golden with nonnegative --extra-jobs and a positive signed 32-bit seed")
    if min(args.read_delay, args.write_delay) < 0:
        parser.error("Response delays must be nonnegative")
    if min(args.input_depth, args.output_depth, args.read_limit, args.write_limit) < 1:
        parser.error("FIFO depths and transaction limits must be positive")
    if args.action == "doctor":
        for name in ("iverilog", "vvp", "yosys"):
            print(name, shutil.which(name) or "missing")
        return
    (ROOT / "build").mkdir(exist_ok=True)
    if args.action == "golden":
        golden_test(args)
    if args.action == "test":
        run(sys.executable, "-m", "unittest", "discover", "-s", "host")
    if args.action in ("model", "test"):
        run(sys.executable, "scripts/gen_log_tables.py", "--check")
    if args.action in ("demo", "profile"):
        if (args.a_bits, args.b_bits) != (8, 4):
            parser.error(f"{args.action} uses A_BITS=8 B_BITS=4")
        args.bench = "processor"
    if args.action in ("compile", "sim", "test", "demo", "profile"):
        if args.action == "compile":
            simulate(args, ROOT / "build")
        else:
            with tempfile.TemporaryDirectory(dir=ROOT / "build") as folder:
                simulate(args, Path(folder))
    if args.action in ("synth", "fpga"):
        synth(args)
    print("PASS", args.action)


if __name__ == "__main__":
    main()
