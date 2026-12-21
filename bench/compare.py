"""Compare three matrix_multiply builds on the same signed inputs, excluding DMA."""

import argparse
import csv
import operator
import shutil
import sys
from pathlib import Path

import reference as ref
from measure import ROOT, simulate, synthesize

CORES = (("exact", ref.exact), ("direct", ref.direct), ("standard", operator.mul))


def parse_args():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--rows", type=int, choices=(1, 2, 4, 8, 16), default=16)
    p.add_argument("--a-bits", type=int, choices=(4, 8), default=8)
    p.add_argument("--b-bits", type=int, choices=(4, 8), default=4)
    p.add_argument("--m", type=int, default=16)
    p.add_argument("--k", type=int, default=64)
    p.add_argument("--n", type=int, default=16)
    p.add_argument("--seed", type=int, default=42)
    mode = p.add_mutually_exclusive_group()
    mode.add_argument("--sim-only", action="store_true", help="skip Yosys synthesis")
    mode.add_argument("--liberty", type=Path, help="also report cell area from a Liberty file")
    args = p.parse_args()
    if min(args.m, args.k, args.n) < 1:
        p.error("M, K and N must be positive")
    if args.k * (1 << (args.a_bits + args.b_bits - 2)) >= (1 << 31):
        p.error("K exceeds the conservative signed 32-bit accumulation bound")
    if args.liberty and not args.liberty.is_file():
        p.error("Cannot read Liberty file")
    required = ["iverilog", "vvp"] + ([] if args.sim_only else ["yosys"])
    missing = [name for name in required if not shutil.which(name)]
    if missing:
        p.error("Missing tools on PATH: " + ", ".join(missing))
    return args


def main():
    args = parse_args()
    config = {k: v for k, v in vars(args).items() if k not in ("sim_only", "liberty")}
    tag = f"a{args.a_bits}_b{args.b_bits}_r{args.rows}_{args.m}x{args.k}x{args.n}_s{args.seed}"
    work = ROOT / "build" / "bench" / tag
    work.mkdir(parents=True, exist_ok=True)
    a, b = ref.workload(args)
    ideal = ref.matmul(a, b, operator.mul)
    pairs = ref.write_tiles(work / "tiles.txt", args, a, b)
    results = []
    for core, (name, multiply) in enumerate(CORES):
        print(f"Checking {name} ({tag})", flush=True)
        folder = work / name
        folder.mkdir(exist_ok=True)
        shutil.copyfile(work / "tiles.txt", folder / "tiles.txt")
        simulate(folder, args, core, pairs)
        predicted = ref.matmul(a, b, ref.direct) if multiply is ref.direct else ideal
        result = ref.score(folder / "results.txt", predicted, ideal, args)
        result.update(ref.scalar_errors(multiply, args.a_bits, args.b_bits))
        print(f"  {result['cycles']} clocks, {result['frobenius_pct']}% matrix error", flush=True)
        results.append(dict(core=name, **config, **result))

    if not args.sim_only:
        for core, result in enumerate(results):
            name = result['core']
            print(f"Mapping {name}", flush=True)
            result.update(synthesize(work / name, args, core))
            print(f"  {result['generic_cells']} cells, {result['logic_levels']} levels", flush=True)

    csv_path = work / "compare.csv"
    with csv_path.open("w", encoding="ascii", newline="") as output:
        for stream in (output, sys.stdout):
            writer = csv.DictWriter(stream, fieldnames=results[0].keys(), lineterminator="\n")
            writer.writeheader()
            writer.writerows(results)
    print(f"Saved {csv_path.relative_to(ROOT)}")
    print("Scalar errors are exhaustive software results. Matrix errors and cycles use RTL.")
    if not args.sim_only:
        print("Generic cell counts and logic levels are proxies. Compare routed timing separately.")


if __name__ == "__main__":
    main()
