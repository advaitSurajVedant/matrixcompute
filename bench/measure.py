"""Icarus measures clocks at the compute interface. Yosys estimates structural cost."""

import json
import os
import re
import shutil
import subprocess
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
TOP = "matrix_multiply"
SOURCES = sorted((ROOT / "rtl/compute").glob("*.sv")) + [ROOT / "rtl/processor/matrix_multiply.sv"]


def parameters(args, core):
    return dict(A_BITS=args.a_bits, B_BITS=args.b_bits, CORE=core, ROWS=args.rows)


def timed_run(label, cmd, folder, timeout):
    print(f"  {label} (limit {timeout}s)", flush=True)
    start = time.monotonic()
    with subprocess.Popen(cmd, cwd=folder) as proc:
        try:
            while proc.poll() is None:
                remaining = timeout - (time.monotonic() - start)
                if remaining <= 0:
                    hint = "Check the last simulated clock and handshake trace for stalls or a delta loop." if cmd[0] == "vvp" else "Check the last tool output."
                    raise SystemExit(f"{label} exceeded {timeout}s in {folder}. {hint}")
                try:
                    proc.wait(timeout=min(10, remaining))
                except subprocess.TimeoutExpired:
                    print(f"  {label} running for {time.monotonic()-start:.0f}s", flush=True)
            if proc.returncode:
                raise SystemExit(f"{label} failed in {folder} (exit {proc.returncode})")
        finally:
            if proc.poll() is None:
                proc.kill()
    elapsed = time.monotonic() - start
    print(f"  {label} completed in {elapsed:.2f}s", flush=True)
    return round(elapsed, 4)


def simulate(folder, args, core, pairs):
    top = "tb_benchmark"
    params = [f"-P{top}.{name}={value}" for name, value in parameters(args, core).items()]
    timed_run(f"{folder.name} Icarus compile", ["iverilog", "-g2012", "-s", top, *params, "-o", "test.vvp",
                    *SOURCES, ROOT / "bench/tb_benchmark.sv"], folder, 90)
    return timed_run(f"{folder.name} simulation of {pairs} pairs",
                     ["vvp", "-n", "test.vvp", f"+pairs={pairs}"],
                     folder, int(os.environ.get("SIM_TIMEOUT", 90)))


def synthesize(folder, args, core):
    work = folder.relative_to(ROOT).as_posix()
    rtl = " ".join(path.relative_to(ROOT).as_posix() for path in SOURCES)
    params = " ".join(f"-set {k} {v}" for k, v in parameters(args, core).items())
    commands = [
        f"read_verilog -sv {rtl}",
        f"chparam {params} {TOP}",
        # Map each reusable module once, then count all physical instances.
        f"synth -top {TOP}",
        "flatten",
        "clean",
        "check -assert",
        f"tee -o {work}/cells.json stat -json",
        f"tee -o {work}/depth.log ltp -noff",
    ]
    if args.liberty:
        lib = f"{work}/cells.lib"
        shutil.copyfile(args.liberty, ROOT / lib)
        commands.extend([
            f"dfflibmap -liberty {lib}",
            f"abc -liberty {lib}",
            "clean",
            f"tee -o {work}/area.log stat -liberty {lib}",
        ])
    script = folder / "synth.ys"
    script.write_text("\n".join(commands) + "\n", encoding="ascii")
    timed_run(f"{folder.name} Yosys synthesis", ["yosys", "-q", "-l", folder / "yosys.log", script],
              ROOT, int(os.environ.get("SYNTH_TIMEOUT", 600)))

    stats = json.loads((folder / "cells.json").read_text(encoding="utf-8"))
    modules = {name.lstrip("\\"): data for name, data in stats["modules"].items()}
    counts = modules[TOP]["num_cells_by_type"]
    cells = sum(n for cell, n in counts.items() if cell != "$scopeinfo")
    depth_log = (folder / "depth.log").read_text(encoding="utf-8")
    depth = re.search(r"length\s*=\s*(\d+)", depth_log)
    if not cells or not depth:
        raise ValueError(f"Missing area or depth estimate. Check {folder / 'yosys.log'}")
    result = dict(generic_cells=cells, logic_levels=int(depth.group(1)))
    if args.liberty:
        area_log = (folder / "area.log").read_text(encoding="utf-8")
        area = re.search(r"Chip area for (?:module|top module) .*?:\s*([\d.eE+-]+)", area_log)
        if not area or re.search(r"area .*unknown", area_log, re.I):
            raise ValueError(f"Could not map every cell. Check {folder / 'area.log'}")
        result["liberty_area"] = float(area.group(1))
    return result
