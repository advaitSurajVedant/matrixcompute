"""Measure W4A8 log error on signed integer inputs using Python models only."""

import argparse
import csv
import math
import random
import sys
from functools import lru_cache
from pathlib import Path

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from bench import reference
from host.golden import matmul

exact_product = lru_cache(maxsize=4096)(reference.exact)


def cases():
    yield "all_products", [[a] for a in range(-128, 128)], [list(range(-8, 8))]
    yield "extremes", [[-128] * 64, [127] * 64], [[-8, 7]] * 64
    yield "coherent", [[-117] * 64], [[7]] * 64
    yield "cancellation", [[35, -35, -35] * 64], [[6], [3], [3]] * 64

    # Each longer reduction extends exactly the same random dot products.
    rng = random.Random(42)
    a = reference.matrix(rng, 16, 256, 8)
    b = reference.matrix(rng, 256, 16, 4)
    for k in (16, 64, 256):
        yield "uniform", [row[:k] for row in a], b[:k]


def flatten(rows):
    return [value for row in rows for value in row]


def rounded(value, shift):
    whole, rem = divmod(abs(value), 1 << shift)
    whole += 2 * rem >= (1 << shift)
    return -whole if value < 0 else whole


def pack(a, b, core, wide, shift):
    scaled = [rounded(x, shift) for x in wide]
    expected = [min(127, max(-128, x)) for x in scaled]
    actual = flatten(matmul(a, b, core=core, wide=False, shift=shift))
    if actual != expected:
        raise ValueError(f"{core} INT8 rounding or saturation mismatch at shift {shift}")
    return actual, sum(x != y for x, y in zip(scaled, actual))


def metrics(name, k, ideal, direct, shift=None, clips=0):
    if len(direct) != len(ideal):
        raise ValueError(f"{name} output length mismatch")
    errors = [y - x for x, y in zip(ideal, direct)]
    energy = sum(x*x for x in ideal)
    relative = 100 * math.sqrt(sum(e*e for e in errors) / energy) if energy else None
    return dict(case=name, k=k, output="INT32" if shift is None else "INT8",
                shift="-" if shift is None else shift, outputs=len(ideal), direct_clips=clips,
                direct_misses=sum(e != 0 for e in errors), max_abs=max(map(abs, errors)),
                mean_abs=round(sum(map(abs, errors)) / len(errors), 6),
                frobenius_pct=round(relative, 6) if relative is not None else "n/a")


def measure(name, a, b):
    k = len(b)
    ideal = flatten(matmul(a, b))
    digits = [sum(map(exact_product, row, col)) for row in a for col in zip(*b)]
    if digits != ideal or flatten(matmul(a, b, core="exact")) != ideal:
        raise ValueError(f"{name} exact log disagrees with integer multiplication")

    direct = flatten(matmul(a, b, core="direct"))
    row = metrics(name, k, ideal, direct)
    if row["max_abs"] > 3*k:
        raise ValueError(f"{name} exceeds the 3K error bound")
    if name == "all_products" and (row["direct_misses"], row["max_abs"]) != (934, 3):
        raise ValueError("Unexpected W4A8 scalar error profile")
    if name == "coherent" and direct[0] - ideal[0] != 3*k:
        raise ValueError("Repeated worst-case product should attain the error bound")
    if name == "cancellation" and (ideal, direct) != ([0], [64]):
        raise ValueError("Unexpected cancellation residual")
    yield row

    if k == 64:
        for shift in (0, 6):
            target, _ = pack(a, b, "exact", ideal, shift)
            actual, clips = pack(a, b, "direct", direct, shift)
            yield metrics(name, k, target, actual, shift, clips)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--csv", type=Path, help="also write the summary to this path")
    args = parser.parse_args()
    rows = [row for case in cases() for row in measure(*case)]

    def report(stream):
        writer = csv.DictWriter(stream, fieldnames=rows[0].keys(), lineterminator="\n")
        writer.writeheader()
        writer.writerows(rows)

    print("W4A8 Python models only. Direct vs integer at the same output format. Exact checked.")
    report(sys.stdout)
    if args.csv:
        args.csv.parent.mkdir(parents=True, exist_ok=True)
        with args.csv.open("w", encoding="ascii", newline="") as output:
            report(output)


if __name__ == "__main__":
    main()
