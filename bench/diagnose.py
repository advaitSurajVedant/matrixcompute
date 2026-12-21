"""Compare paired W4A8 processor runs. Each group varies one factor at a time."""

import argparse
import csv
import os
import re
import subprocess
import tempfile
import time
from functools import partial
from concurrent.futures import ThreadPoolExecutor, as_completed
from dataclasses import asdict, dataclass
from pathlib import Path

from run import CORES, PROCESSOR, ROOT, need

OUT = ROOT / "build/diagnostics"
TOP = "tb_matrix_processor"


@dataclass(frozen=True)
class Build:
    core: str = "direct"
    rows: int = 16
    input_depth: int = 8
    output_depth: int = 1
    read_limit: int = 16
    write_limit: int = 24
    converters: int = 16
    a_panel: int = 0


@dataclass(frozen=True)
class Job:
    m: int = 16
    k: int = 16
    n: int = 16
    packed: bool = False
    read_delay: int = 0
    write_delay: int = 0
    read_gap: int = 0
    write_gap: int = 0
    split_a: bool = False
    split_c: bool = False


def regression():
    """Repeat the same shapes and stalls across cores, separate from the default sweeps."""
    delays = dict(read_delay=64, write_delay=96)
    shapes = ((16,64,16), (16,32,16), (1,32,16), (17,35,33), (21,35,33), (16,192,16))
    for core in CORES:
        build = Build(core=core)
        for m, k, n in shapes:
            for group, params in (("ideal", {}), ("delayed", delays),
                                  ("readgap", dict(read_gap=3)), ("writegap", dict(write_gap=3)),
                                  ("mixed", dict(**delays, read_gap=3, write_gap=3))):
                yield group, build, Job(m, k, n, **params)
        for job in (Job(17,35,33,packed=True), Job(21,35,33,packed=True,read_gap=3,write_gap=3),
                    Job(16,1,96,write_gap=3), Job(split_a=True,split_c=True)):
            yield "edge", build, job


def cases():
    for panel in (0, 1):
        for job in (Job(17,35,33), Job(17,35,33,read_gap=3),
                    Job(17,35,33,read_delay=64,write_delay=96),
                    Job(1,64,32,split_a=True), Job(1,65,32)):
            yield "panel", Build(a_panel=panel), job
    for count in (16,32,64,256):
        yield "converters", Build(converters=count), Job(m=17,k=35,n=33,packed=True)
    for core in CORES:
        yield "core", Build(core=core), Job(k=64)
    for rows in (1, 2, 4, 8, 16):
        yield "rows", Build(rows=rows), Job(k=32)
        yield "vector", Build(rows=rows), Job(m=1, k=32)
        yield "partial", Build(rows=rows), Job(m=21, k=35, n=33, packed=True)
    for axis, sizes in (("m", (1, 15, 16, 17)), ("n", (15, 16, 17)), ("k", (1, 15, 16, 17, 64))):
        for size in sizes:
            yield "edge_" + axis, Build(), Job(**{axis: size})
    for m, n in ((16, 64), (32, 32), (64, 16)):
        yield "reuse", Build(), Job(m=m, n=n)
    for flag in ("aligned", "split_a", "split_c"):
        yield "page", Build(), Job(split_a=flag == "split_a", split_c=flag == "split_c")
    for delay in (0, 32, 96):
        yield "read_delay", Build(), Job(k=192, read_delay=delay)
        yield "write_delay", Build(), Job(n=96, write_delay=delay)
    for gap in (0, 1, 3):
        yield "read_gap", Build(), Job(k=192, read_gap=gap)
        yield "write_gap", Build(), Job(n=96, write_gap=gap)
    for depth in (1, 2, 4, 8, 16):
        yield "inputs", Build(input_depth=depth), Job(k=192, read_delay=64)
    for limit in (1, 4, 8, 16, 32):
        yield "reads", Build(read_limit=limit), Job(k=192, read_delay=64)
    for depth in (1, 2, 4):
        yield "overlap", Build(output_depth=depth), Job(k=64, n=32)
        yield "outputs", Build(output_depth=depth), Job(n=96, write_delay=96)
    for limit in (1, 4, 8, 16, 24, 32):
        yield "writes", Build(write_limit=limit), Job(n=96, write_delay=96)
    for packed in (False, True):
        yield "pack", Build(), Job(k=64, packed=packed)
        yield "pack_slow", Build(), Job(k=64, write_gap=3, packed=packed)
        yield "pack_many", Build(), Job(n=96, write_delay=96, packed=packed)
    for k in (1, 16, 64):
        yield "mixed", Build(), Job(k=k, n=96, read_delay=64, write_delay=96)


def invoke(cmd):
    try:
        result = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True,
                                timeout=int(os.getenv("SIM_TIMEOUT", "90")))
    except subprocess.TimeoutExpired as exc:
        raise SystemExit(f"Timeout: {exc}") from exc
    if result.returncode:
        raise SystemExit(f"{cmd}\n{result.stdout[-1200:]}\n{result.stderr[-1200:]}")
    return result.stdout


def compile_build(build, folder):
    name = "_".join(map(str, asdict(build).values()))
    binary = Path(folder) / (name + ".vvp")
    params = dict(A_PANEL=build.a_panel, CONVERTERS=build.converters, CORE=CORES[build.core], ROWS=build.rows,
                  INPUT_DEPTH=build.input_depth, OUTPUT_DEPTH=build.output_depth,
                  MAX_READ_OUTSTANDING=build.read_limit, MAX_WRITE_OUTSTANDING=build.write_limit)
    invoke(["iverilog", "-g2012", "-s", TOP, "-o", binary,
            *(f"-P{TOP}.{key}={value}" for key, value in params.items()), *PROCESSOR, f"tb/{TOP}.sv"])
    return binary


def measure(binary, build, job):
    args = [f"+{key}" if isinstance(value, bool) else f"+{key}={value}"
            for key, value in asdict(job).items() if value is not False]
    start = time.monotonic()
    output = invoke(["vvp", "-n", binary, "+profile", *args])
    seconds = round(time.monotonic() - start, 4)
    stats = {k: int(v) for k, v in re.findall(r"(\w+)=(\d+)", output) if k not in ("wide", "shift")}
    mt, kt, nt = ((v+15)//16 for v in (job.m, job.k, job.n))
    tiles = mt*nt
    digits = 2 if build.core == "exact" else 1
    groups = (job.m + build.rows - 1) // build.rows
    a_tiles = mt*kt if build.a_panel and kt <= 4 else tiles*kt
    expected = dict(issue=groups*nt*job.k*digits,
                    reads=a_tiles*4+tiles*kt*2+1, writes=tiles*(4 if job.packed else 16))
    if any(stats.get(k) != v for k, v in expected.items()) or "peak_output" not in stats:
        raise SystemExit(f"Unexpected issue or transfer counts for {build} {job}: {output}")
    if stats["peak_input"] > build.input_depth or stats["peak_output"] > build.output_depth:
        raise SystemExit(f"Queue overflow for {build} {job}")
    if tiles == 1 and kt == 1 and not job.packed:
        if stats["ar"] != 3 + job.split_a or stats["aw"] != 4 + job.split_c:
            raise SystemExit(f"Unexpected 4 KiB split for {job}")
    if job == Job(k=64, n=32):
        if stats["handoffs"] != 1 or stats["write_issue_overlap"] != 16:
            raise SystemExit(f"Lost tile handoff or write overlap for {build}")
    if job == Job(n=96, write_delay=96) and build.write_limit >= 24:
        if stats["peak_aw"] <= 4 or stats["output_wait"] or stats["handoffs"] != tiles-1:
            raise SystemExit(f"Write responses blocked a tile for {build}")
    macs = job.m*job.k*job.n
    actual = (stats["reads"]-1)*64
    unique = kt*(mt*256 + nt*128)
    startup = stats["first_issue"] - 1
    waits = stats["input_wait"] + stats["between_tiles"] + stats["output_wait"]
    drain = stats["last_result"] - startup - stats["issue"] - waits
    latency = {"standard": 2, "direct": 5, "exact": 4}[build.core]
    packing = 256 // build.converters if job.packed else 0
    if drain != tiles * (latency + packing):
        raise SystemExit(f"Unaccounted clocks for {build} {job}: {output}")
    return dict(**asdict(build), **asdict(job), **stats,
                simulation_s=seconds, startup=startup, drain=drain,
                operand_bytes=actual, output_bytes=stats["writes"]*64,
                useful_macs_per_clock=round(macs/stats["busy"], 3),
                useful_lane_pct=round(100*job.m*job.n/(16*build.rows*groups*nt), 2),
                duplicate_read_bytes=actual-unique, tail=stats["busy"]-stats["last_result"])


def run(selected, workers):
    # Compile once per hardware configuration and reuse identical baselines across groups.
    configs = dict.fromkeys(build for _, build, _ in selected)
    pairs = dict.fromkeys((build, job) for _, build, job in selected)
    print(f"{len(configs)} builds, {len(pairs)} simulations, {workers} workers", flush=True)
    with tempfile.TemporaryDirectory(dir=OUT) as folder, ThreadPoolExecutor(max_workers=workers) as pool:
        binaries = dict(zip(configs, pool.map(partial(compile_build, folder=folder), configs)))
        pending = {pool.submit(measure, binaries[b], b, j): (b, j) for b, j in pairs}
        results = {}
        for i, task in enumerate(as_completed(pending), 1):
            results[pending[task]] = task.result()
            if i % 5 == 0 or i == len(pending):
                print(f"Checked {i}/{len(pending)}", flush=True)
    return [dict(group=g, **results[b, j]) for g, b, j in selected]


def report(rows, path):
    with path.open("w", newline="", encoding="utf-8") as out:
        writer = csv.DictWriter(out, fieldnames=rows[0].keys())
        writer.writeheader()
        writer.writerows(rows)
    print("Group        Changed setting     Busy   In  Out  Overlap   MAC/clk   Lane%  Reread bytes")
    for group in dict.fromkeys(r["group"] for r in rows):
        subset = [r for r in rows if r["group"] == group]
        fields = [k for k in (*asdict(Build()), *asdict(Job())) if len({r[k] for r in subset}) > 1]
        for r in subset:
            label = " ".join(f"{k}={r[k]}" for k in fields if len(fields) == 1 or r[k] is not False) or "aligned"
            print(f"{group:12} {label:18} {r['busy']:5} {r['input_wait']+r['between_tiles']:4} "
                  f"{r['output_wait']:4} {r['write_issue_overlap']:8} {r['useful_macs_per_clock']:9.3f} "
                  f"{r['useful_lane_pct']:7} {r['duplicate_read_bytes']:13}")
    print(f"Wrote {path}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--jobs", type=int, default=3)
    parser.add_argument("--group", choices=sorted({"regression"} | {g for g, _, _ in cases()}))
    args = parser.parse_args()
    if args.jobs < 1:
        parser.error("--jobs must be positive")
    need("iverilog", "vvp")
    OUT.mkdir(parents=True, exist_ok=True)
    if args.group == "regression":
        selected = list(regression())
    else:
        selected = [case for case in cases() if args.group in (None, case[0])]
    rows = run(selected, args.jobs)
    report(rows, OUT / f"{args.group or 'processor'}.csv")


if __name__ == "__main__":
    main()
