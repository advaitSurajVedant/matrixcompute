"""Signed arithmetic reference and shared 16x16 tile stimulus."""

import math
import random
from host.golden import direct

SIDE = 16


def log_product(a, b, scale):
    if a == 0 or b == 0:
        return 0
    qa = round(scale * math.log2(abs(a)))
    qb = round(scale * math.log2(abs(b)))
    magnitude = round(2 ** ((qa + qb) / scale))
    return -magnitude if (a < 0) != (b < 0) else magnitude


def split(x):
    low = (x + 8) % 16 - 8
    return low, (x - low) // 16


# This software model exercises the bounded code separately from the generated
# RTL tables. The scoreboard in host.golden still uses ordinary multiplication.
def digit_code(x):
    return round(61 * math.log2(abs(x))) % 64


def inverse_digits():
    products = {}
    for a in range(1, 9):
        for b in range(1, 9):
            index = (digit_code(a) + digit_code(b)) % 64
            if products.setdefault(index, a*b) != a*b:
                raise ValueError(f"Conflicting products at address {index}")
    return products


DIGITS = inverse_digits()


def digit_product(a, b):
    if not a or not b:
        return 0
    value = DIGITS[(digit_code(a) + digit_code(b)) % 64]
    return -value if (a < 0) != (b < 0) else value


def exact(a, b):
    lo_a, hi_a = split(a)
    lo_b, hi_b = split(b)
    low = digit_product(lo_a, lo_b)
    cross = digit_product(lo_a, hi_b) + digit_product(hi_a, lo_b)
    return low + (cross << 4) + (digit_product(hi_a, hi_b) << 8)


def values(bits):
    limit = 1 << (bits - 1)
    return range(-limit, limit)


def scalar_errors(multiply, a_bits, b_bits):
    mismatches = 0
    worst = 0.0
    for a in values(a_bits):
        for b in values(b_bits):
            target = a * b
            delta = abs(multiply(a, b) - target)
            if delta:
                if not target or multiply is not direct:
                    raise ValueError(f"Unexpected arithmetic error at {a} x {b}")
                mismatches += 1
                worst = max(worst, delta / abs(target))
    return dict(scalar_misses=mismatches, scalar_worst_pct=round(100 * worst, 6))


def matrix(rng, rows, cols, bits):
    domain = values(bits)
    return [[rng.choice(domain) for _ in range(cols)] for _ in range(rows)]


def workload(args):
    rng = random.Random(args.seed)
    a = matrix(rng, args.m, args.k, args.a_bits)
    b = matrix(rng, args.k, args.n, args.b_bits)
    a[0][0], b[0][0] = min(values(args.a_bits)), min(values(args.b_bits))
    return a, b


def origins(rows, cols):
    for i in range(0, rows, SIDE):
        for j in range(0, cols, SIDE):
            yield i, j


def pack(data, row, col, bits):
    word = 0
    mask = (1 << bits) - 1
    for i, line in enumerate(data[row:row + SIDE]):
        for j, value in enumerate(line[col:col + SIDE]):
            word |= (value & mask) << ((i * SIDE + j) * bits)
    return f"{word:x}"


def write_tiles(path, args, a, b):
    pairs = 0
    with path.open("w", encoding="ascii") as stream:
        for i, j in origins(args.m, args.n):
            for k in range(0, args.k, SIDE):
                valid = min(SIDE, args.k - k)
                print(int(k == 0), int(k + valid == args.k), valid,
                      pack(a, i, k, args.a_bits), pack(b, k, j, args.b_bits), file=stream)
                pairs += 1
    return pairs


def score(path, expected, ideal, args):
    lines = path.read_text(encoding="ascii").splitlines()
    tiles = list(origins(args.m, args.n))
    if len(lines) != len(tiles):
        raise ValueError(f"Expected {len(tiles)} tiles, received {len(lines)}")
    cycles = error_sq = target_sq = peak = 0
    for (i, j), line in zip(tiles, lines):
        count, packed = line.split()
        if int(count) <= cycles:
            raise ValueError("Non-increasing cycle counter")
        cycles = int(count)
        word = int(packed, 16)
        for lane in range(SIDE * SIDE):
            row, col = i + lane // SIDE, j + lane % SIDE
            valid = row < args.m and col < args.n
            want = expected[row][col] if valid else 0
            got = (word & 0x7fffffff) - (word & 0x80000000)
            word >>= 32
            if got != want:
                raise ValueError(f"RTL C[{row},{col}] = {got}, expected {want}")
            if valid:
                target = ideal[row][col]
                error_sq += (got - target) ** 2
                target_sq += target ** 2
                peak = max(peak, abs(got - target))
    relative = 100 * math.sqrt(error_sq / target_sq) if target_sq else None
    return dict(cycles=cycles, useful_macs_per_cycle=round(args.m * args.n * args.k / cycles, 4),
                max_abs_error=peak, frobenius_pct=round(relative, 6) if relative is not None else "n/a")
