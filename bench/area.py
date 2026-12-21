"""Measure W4A8 arithmetic blocks and integration costs, with all ports live.

python3 -m bench.area --flow early xcup --block pe row array --jobs 3
Late flattening reproduces bench.measure's hierarchy order for integration tops.
The rtl flow counts word operators before mapping. Generic depth is measured in
cells and comb excludes flip-flops. xcup_nd disables DSP inference.
The mux column counts generic MUX gates or FPGA MUXF primitives before
packing or routing. Standalone blocks overlap and must not be summed.
"""

import argparse
import csv
import json
import re
import subprocess
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CORES = ("exact", "direct", "standard")
BLOCKS = {
    "mul84": ("area_mul", {}),
    "mul44": ("area_mul", {"A_BITS": 4}),
    "exact": ("log_exact", {}),
    "direct": ("log_direct", {}),
    "digit_decode": ("matrix_digit_product", {}),
    "decode7": ("matrix_exp7", {}),
    "round": ("area_round", {}),
    "acc": ("area_acc", {}),
    "descriptor": ("matrix_descriptor", {}),
    "writer": ("matrix_write_dma", {}),
    "output_fifo": ("matrix_output_fifo", {}),
    "fifo": ("matrix_input_fifo", {}),
    "panel": ("matrix_input_fifo", {"A_PANEL": 1}),
    "formatter": ("tile_result", {}),
    "formatter32": ("tile_result", {"CONVERTERS": 32}),
    "formatter64": ("tile_result", {"CONVERTERS": 64}),
    "formatter256": ("tile_result", {"CONVERTERS": 256}),
}
for bits in (4, 8):
    for direct in (0, 1):
        BLOCKS[f"{CORES[direct]}{bits}"] = ("log_encode", dict(BITS=bits, DIRECT=direct))
INTEGRATED = {
    "pe": ("area_row", {"COLS": 1}),
    "row": ("area_row", {}),
    "array": ("matrix_array", {}),
    "multiply": ("matrix_multiply", {}),
    "multiply8": ("matrix_multiply", {"ROWS": 8}),
    "processor": ("matrix_processor", {}),
}


def resources(folder, top, flow):
    stats = json.loads((folder / "cells").read_text())
    # Yosys can rename the parameterized top before generic mapping.
    data = stats.get("design") or stats["modules"]["\\" + top]
    counts = data["num_cells_by_type"]
    counts.pop("$scopeinfo", None)

    def count(*prefix):
        return sum(n for cell, n in counts.items() if cell.startswith(prefix))

    if not counts:
        raise ValueError(f"Empty synthesis in {folder}")
    if flow == "rtl":
        return dict(add=counts.get("$add", 0), sub=counts.get("$sub", 0),
                    mul=counts.get("$mul", 0))
    if flow.startswith("xcup"):
        return dict(ff=count("FD"), comb="", mux=count("MUXF"), depth="",
                    lut=count("LUT"), carry=count("CARRY"), dsp=count("DSP"),
                    bram=count("RAMB"), lutram=count("RAM") - count("RAMB"))
    depth = re.search(r"length\s*=\s*(\d+)", (folder / "depth").read_text())
    ff = sum(n for cell, n in counts.items() if "DFF" in cell)
    return dict(ff=ff, comb=sum(counts.values()) - ff, mux=count("$_MUX"),
                depth=int(depth[1]), lut="", carry="", dsp="", bram="", lutram="")


def measure(job):
    root, rtl, block, top, parameters, flow = job
    core = CORES[parameters["CORE"]] if "CORE" in parameters else ""
    folder = root / f"{block}_{core}_{flow}"
    folder.mkdir()
    sources = sorted((rtl / "compute").glob("*.sv"))
    if (rtl / "processor" / f"{top}.sv").is_file():
        # Keep the file order identical across integrated tops. Yosys 0.23
        # mapping can vary with generated wire names and source order.
        sources += sorted((rtl / "processor").glob("*.sv"))
    else:
        sources.append(ROOT / "bench/area.sv")
    commands = ["read_verilog -sv " + " ".join(f'"{src}"' for src in sources)]
    if parameters:
        settings = " ".join(f"-set {k} {v}" for k, v in parameters.items())
        commands.append(f"chparam {settings} {top}")
    if flow == "rtl":
        commands.extend([f"hierarchy -top {top}", "proc", "flatten", "opt"])
    elif flow.startswith("xcup"):
        option = "-nodsp" if flow == "xcup_nd" else ""
        commands.append(f"synth_xilinx -top {top} -family xcup -flatten -noiopad -noclkbuf {option}")
    else:
        commands += ([f"synth -top {top}", "flatten", "clean"] if flow == "late"
                     else [f"synth -flatten -top {top}"])
        commands.append("tee -o depth ltp -noff")
    commands += ["check -assert", "tee -o cells stat -json"]
    (folder / "map.ys").write_text("\n".join(commands) + "\n")
    print("Mapping", folder.name, flush=True)
    start = time.monotonic()
    with (folder / "map.log").open("w") as log:
        proc = subprocess.Popen(["yosys", "-q", "map.ys"], stdout=log,
                                stderr=subprocess.STDOUT, cwd=folder)
        while True:
            try:
                if proc.wait(timeout=30):
                    raise RuntimeError(f"Synthesis failed, see {log.name}")
                break
            except subprocess.TimeoutExpired:
                print("Still mapping", folder.name, flush=True)
    elapsed = round(time.monotonic() - start, 3)
    print(f"Mapped {folder.name} in {elapsed:.2f}s", flush=True)
    return dict(block=block, core=core, flow=flow, **resources(folder, top, flow), seconds=elapsed)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--flow", nargs="+", choices=("rtl", "early", "late", "xcup", "xcup_nd"),
                        default=["early", "xcup"])
    focused = ("formatter", "fifo", "panel", "descriptor", "writer", "output_fifo")
    parser.add_argument("--block", nargs="+", choices=[*BLOCKS, *INTEGRATED],
                        default=[k for k in BLOCKS if not k.startswith(focused)] + ["pe", "row"])
    parser.add_argument("--core", nargs="+", choices=CORES, default=CORES)
    parser.add_argument("--jobs", type=int, default=2)
    parser.add_argument("--rtl", type=Path, default=ROOT / "rtl")
    parser.add_argument("--legacy-clear", action="store_true",
                        help="Reproduce fa48042 and 7d56644 post-add clear in acc, pe, row probes")
    args = parser.parse_args()
    if args.jobs < 1:
        parser.error("--jobs must be positive")
    out = ROOT / "build/area"
    out.mkdir(exist_ok=True, parents=True)
    root = Path(tempfile.mkdtemp(dir=out))
    print(root, flush=True)
    jobs = []
    for block in dict.fromkeys(args.block):
        top, base = (BLOCKS | INTEGRATED)[block]
        # The five-fractional-bit baseline used a different decoder name.
        if block == "digit_decode" and "module matrix_exp5 " in (
                args.rtl / "compute/log_tables.sv").read_text():
            top = "matrix_exp5"
        for core in (dict.fromkeys(args.core) if block in INTEGRATED else [None]):
            params = dict(base, CORE=CORES.index(core)) if core else base
            if args.legacy_clear and block in ("acc", "pe", "row"):
                params = dict(params, LEGACY_CLEAR=1)
            for flow in dict.fromkeys(args.flow):
                if block == "pe" and flow == "late":
                    parser.error("One PE requires early flattening to prune unused columns")
                jobs.append((root, args.rtl.resolve(), block, top, params, flow))
    with ThreadPoolExecutor(args.jobs) as pool, (root / "area.csv").open("w", newline="") as f:
        for i, result in enumerate(pool.map(measure, jobs)):
            if i == 0:
                columns = "block core flow ff comb mux depth lut carry dsp bram lutram add sub mul seconds"
                writer = csv.DictWriter(f, fieldnames=columns.split(), lineterminator="\n")
                writer.writeheader()
            writer.writerow(result)
            f.flush()
    print(root / "area.csv")


if __name__ == "__main__":
    main()
