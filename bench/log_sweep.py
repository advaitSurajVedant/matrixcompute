"""Simulate and synthesize isolated W4A8 log arrays.
Run python3 -m bench.log_sweep --rows 16 to map the full array, or --acc
for isolated digit sign restoration plus accumulator variants. The log sweep
checks all W4A8 operand pairs on a single row before mapping each array.
Errors describe the independent Python model. Uniform is a 16x64x16 job.
Scale multiplies log2 before rounding. Only exact 61 wraps modulo 64.
Plain variants keep both shifts live. Mask is production exact. Shared
adds a fifth stage to select among eight products per row for direct.
Use --approx to compare Q7 with a segmented inverse and Mitchell encoding.

Generic depth counts cells. LUT, FD, CARRY, MUXF and DSP count mapped primitives
before packing or routing. No timing constraints or frequency claims.
"""

import argparse
from concurrent.futures import ThreadPoolExecutor
import csv
import json
import math
import re
from pathlib import Path
import subprocess
import tempfile

from bench.accuracy import cases, flatten, metrics
from bench.reference import log_product
from host.golden import matmul
from scripts.gen_log_tables import digit_tables, log_table, rom


def variant(path, scale, direct):
    """Build local copies with the same stages and register boundaries."""
    sources = {p.name: p.read_text() for p in Path("rtl/compute").glob("*.sv")}
    tables = sources["log_tables.sv"]
    if direct:
        # Keep 7 fractional positions on the bus. Trailing constant zeros
        # disappear during optimization, including the unused ROM address bits.
        frac = scale.bit_length() - 1
        logs = {x: q << (7 - frac) for x, q in log_table(frac, 128).items()}
        tables = tables[:tables.index("module matrix_log7")] + rom(
            "matrix_log7", 8, 10, logs, "Whole operand") + "\n" + rom(
            "matrix_exp7", 7, 15,
            {i << (7-frac): math.floor(2**(i/scale) * 16384) for i in range(scale)},
            "Fractional inverse") + "\n"
    else:
        bits = {32: 8, 18: 7, 61: 6}[scale]
        codes, products = digit_tables(scale, bits)
        width = max(codes.values()).bit_length()
        tables = rom("matrix_digit_log", 4, width, codes, "Digit") + "\n" + rom(
            "matrix_digit_product", bits, 7, products, "Inverse") + "\n" + tables[
                tables.index("module matrix_log7"):]
        for file, before, after in (
            ("log_encode.sv", "[5:0] encoded", f"[{width-1}:0] encoded"),
            ("log_encode.sv", "4'b0, encoded", f"{10-width}'b0, encoded"),
            ("matrix_array.sv", "][5:0]", f"][{width-1}:0]"),
            ("log_exact.sv", "[5:0] a_log", f"[{width-1}:0] a_log"),
            ("log_exact.sv", "[5:0] sum", f"[{bits-1}:0] sum"),
        ):
            if before not in sources[file]:
                raise ValueError(f"Update variant generator for {file}")
            sources[file] = sources[file].replace(before, after)
    sources["log_tables.sv"] = tables
    for file, source in sources.items():
        (path / file).write_text(source)
    tb = Path("tb/tb_matrix_array.sv").read_text()
    (path / "test.v").write_text(tb.replace("128.0", f"{scale}.0"))


def simulate(path, top, sources, *params):
    with (path / "simulation.log").open("w") as log:
        for cmd in (["iverilog", "-g2012", "-s", top, *params, "-o", "test.vvp", *sources],
                    ["vvp", "-n", "test.vvp"]):
            print(path.name, *cmd[:2], flush=True)
            subprocess.run(cmd, cwd=path, stdout=log, stderr=subprocess.STDOUT,
                           check=True, timeout=60)


def synth(path, top, settings):
    read = f"read_verilog -sv *.sv; chparam {settings} {top}; "
    script = (read + f"synth_xilinx -family xcup -flatten -noiopad -noclkbuf -top {top}; "
              "tee -o stats.json stat -json; design -reset; " + read +
              f"synth -flatten -top {top}; tee -o generic.json stat -json; tee -o depth ltp -noff")
    with (path / "yosys.log").open("w") as log:
        print("Synthesis", path, flush=True)
        proc = subprocess.Popen(["yosys", "-q", "-p", script], cwd=path, stdout=log,
                                stderr=subprocess.STDOUT)
        while True:
            try:
                if proc.wait(timeout=30):
                    raise RuntimeError(f"Synthesis failed, see {log.name}")
                break
            except subprocess.TimeoutExpired:
                print("Still synthesizing", path.name, flush=True)
    return stats(path)


def stats(path):
    cells = json.loads((path / "stats.json").read_text())["design"]["num_cells_by_type"]
    generic = json.loads((path / "generic.json").read_text())["design"]["num_cells"]
    depth = int(re.search(r"length=(\d+)", (path / "depth").read_text())[1])
    result = dict(generic=generic, depth=depth)
    for prefix in ("LUT", "FD", "CARRY", "MUXF", "DSP"):
        result[prefix] = sum(v for k, v in cells.items() if k.startswith(prefix))
    return result


def accumulator(config):
    root, k, fold, early = config
    width = (1024 * k).bit_length() + 1 if k else 32
    path = root / f"acc_{width}_{fold}_{early}"
    path.mkdir()
    (path / "acc.sv").write_text(Path("bench/acc_sweep.sv").read_text())
    return dict(max_k=k or "full", width=width, fold=fold, input_clear=early,
                **synth(path, "acc_sweep", f"-set WIDTH {width} -set FOLD {fold} -set INPUT_CLEAR {early}"))


def approximate(x, y, kind):
    """Independent arithmetic specification for W4A8 alternatives."""
    if not x or not y:
        return 0
    if kind == "mitchell":
        def log(a):
            e = a.bit_length() - 1
            return e + a / (1 << e) - 1
        q = log(abs(x)) + log(abs(y))
        exponent = int(q)
        fraction = 1 + q - exponent
    else:
        q = sum(round(128 * math.log2(abs(a))) for a in (x, y))
        exponent, f = divmod(q, 128)
        i, t = divmod(f, 16)
        lo, hi = (round(16384 * 2**(j/8)) for j in (i, i+1))
        fraction = ((16-t)*lo + t*hi) / (16 * 16384)
    magnitude = int(fraction * (1 << exponent) + 0.5)
    return -magnitude if x*y < 0 else magnitude


def alternative(path, kind):
    (path / "approx.sv").write_text(Path("bench/approx.sv").read_text())
    for module in (["log", "exp"] if kind == "mitchell" else ["exp"]):
        src = path / ("log_direct.sv" if module == "exp" else "log_encode.sv")
        src.write_text(src.read_text().replace(f"matrix_{module}7", f"{kind}_{module}"))
    # Keep the array scoreboard, bubbles, reset and tag checks unchanged.
    with (path / "reference.hex").open("w") as f:
        for x in range(-128, 128):
            for y in range(-8, 8):
                print(f"{approximate(x, y, kind) & 0xffffffff:08x}", file=f)
    tb = path / "test.v"
    text = tb.read_text()
    start = text.index("    // Use real arithmetic")
    end = text.index("    // Combine shifted")
    tb.write_text(text[:start] + """
    integer expected_products [0:4095];
    initial $readmemh("reference.hex", expected_products);
    function automatic integer reference(input integer x, input integer y);
        reference = expected_products[(x+128)*16 + y+8];
    endfunction

""" + text[end:])


def measure(config):
    root, core, scale, rows, kind = config
    mode = "direct" if core else "exact"
    path = root / f"{mode}_{scale}_{rows}{kind}"
    path.mkdir(parents=True, exist_ok=True)
    print("Testing", path, flush=True)
    variant(path, scale, core)
    product = lambda x, y: log_product(x, y, scale)
    if kind in ("segment", "mitchell"):
        alternative(path, kind)
        product = lambda x, y: approximate(x, y, kind)
    if kind == "shared":
        # Expand the scoreboard and flush to match the extra selection stage.
        src = path / "matrix_array.sv"
        text = src.read_text().replace("? 4 : 1", "? 5 : 1")
        marker = "    end else begin : log_array"
        if marker not in text:
            raise ValueError("Update shared-row insertion point")
        src.write_text(text.replace(marker, Path("bench/shared.svh").read_text() + marker))
        tb = path / "test.v"
        tb.write_text(tb.read_text().replace("? 3 : 0", "? 4 : 0").replace("[3:0] pending", "[4:0] pending")
                      .replace("[0:3]", "[0:4]").replace("pending[2:0]", "pending[3:0]")
                      .replace("i = 3;", "i = 4;").replace("repeat (4)", "repeat (5)"))
    if not kind and core == 0:
        src = path / "matrix_array.sv"
        mask = "part & {B_BITS == 8, A_BITS == 8}"
        if mask not in src.read_text():
            raise ValueError("Update digit mask for baseline comparison")
        src.write_text(src.read_text().replace(mask, "part"))
    sources = sorted(p.name for p in path.glob("*.sv")) + ["test.v"]
    simulate(path, "tb_matrix_array", sources, f"-Ptb_matrix_array.CORE={core}")
    result = dict(core=mode, scale=scale, rows=rows, variant=kind or "plain",
                  stages=3 + core + int(kind == "shared"), issues_per_k=2-core,
                  **synth(path, "matrix_array", f"-set CORE {core} -set ROWS {rows}"))
    for name, a, b in cases():
        if name != "all_products" and (name != "uniform" or len(b) != 64):
            continue
        ideal = flatten(matmul(a, b))
        actual = ([sum(product(x, y) for x, y in zip(row, col))
                   for row in a for col in zip(*b)] if core else ideal)
        error = metrics(name, len(b), ideal, actual)
        if name == "all_products":
            result.update(misses=error["direct_misses"], max_abs=error["max_abs"],
                          mean_abs=error["mean_abs"])
        else:
            result["uniform_k64_pct"] = error["frobenius_pct"]
    print(result, flush=True)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--jobs", type=int, default=3)
    parser.add_argument("--rows", type=int, default=1, choices=(1, 2, 4, 8, 16))
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--approx", action="store_true", help="compare direct approximations")
    mode.add_argument("--acc", action="store_true", help="measure accumulator variants instead")
    args = parser.parse_args()
    folder = Path("build/log_sweep")
    folder.mkdir(parents=True, exist_ok=True)
    root = Path(tempfile.mkdtemp(dir=folder))
    print(root, flush=True)
    if args.approx:
        configs = [(root, 1, 128, args.rows, k) for k in ("", "segment", "mitchell")]
    elif args.acc:
        simulate(root, "tb_acc", [str(Path("bench/acc_sweep.sv").resolve())])
        configs = [(root, k, 0, 0) for k in (256, 1024, 4096, 8192, 16384, 65536, 0)]
        configs.extend([(root, 0, 1, 1), (root, 0, 0, 1)])
    else:
        configs = [(root, 0, scale, args.rows, "") for scale in (32, 18, 61)]
        configs += [(root, 1, 1 << bits, args.rows, "") for bits in range(3, 8)]
        configs.extend([(root, 0, 61, args.rows, "mask"), (root, 1, 128, args.rows, "shared")])
    with ThreadPoolExecutor(args.jobs) as pool:
        results = list(pool.map(accumulator if args.acc else measure, configs))
    with (root / "sweep.csv").open("w", newline="") as f:
        writer = csv.DictWriter(f, results[0], lineterminator="\n")
        writer.writeheader()
        writer.writerows(results)
    print(root / "sweep.csv")


if __name__ == "__main__":
    main()
