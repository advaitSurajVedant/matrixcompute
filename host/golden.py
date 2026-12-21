"""Untiled signed matrix reference. No RTL tables, packing or cycle model."""

import math
import operator
from functools import lru_cache


@lru_cache(maxsize=65536)
def direct(a, b):
    """Reconstruct a signed product from two nearest 1/128-bit log codes."""
    if not a or not b:
        return 0
    qa = round(128 * math.log2(abs(a)))
    qb = round(128 * math.log2(abs(b)))
    product = round(2 ** ((qa + qb) / 128))
    return -product if (a < 0) != (b < 0) else product


def _rows(matrix, width, bits):
    limit = 1 << (bits - 1)
    for row in matrix:
        if len(row) != width:
            raise ValueError("Ragged matrix rows")
        values = list(map(operator.index, row))
        if min(values) < -limit or max(values) >= limit:
            raise ValueError(f"Input outside signed INT{bits}")
        yield values


def _pack(value, bits, shift):
    """Round ties away from zero and clamp only the completed dot product."""
    if shift:
        magnitude = (abs(value) + (1 << (shift - 1))) >> shift
        value = -magnitude if value < 0 else magnitude
    limit = 1 << (bits - 1)
    return max(-limit, min(limit - 1, value))


def matmul(a, b, *, a_bits=8, b_bits=4, wide=True, shift=0, core="standard"):
    """Return logical C rows. Both exact cores use ordinary integer multiplication."""
    if core not in ("standard", "exact", "direct"):
        raise ValueError("Unknown arithmetic core")
    if any(type(bits) is not int or bits not in (4, 8) for bits in (a_bits, b_bits)):
        raise ValueError("Expected signed INT4 or INT8 operands")
    if type(wide) is not bool or type(shift) is not int or not 0 <= shift <= 31:
        raise ValueError("Expected a boolean wide flag and a shift from 0 to 31")
    if not len(a) or not len(b):
        raise ValueError("Both matrices must be nonempty")
    m, k, n = len(a), len(a[0]), len(b[0])
    if not all(0 < d < (1 << 32) for d in (m, k, n)):
        raise ValueError("Each dimension must be a positive uint32")
    if k != len(b):
        raise ValueError("Inner dimensions differ")
    if k * (1 << (a_bits + b_bits - 2)) >= 1 << 31:
        raise ValueError("K exceeds the safe INT32 accumulation bound")

    multiply = direct if core == "direct" else operator.mul
    columns = list(zip(*_rows(b, n, b_bits)))
    result = []
    for row in _rows(a, k, a_bits):
        sums = [sum(map(multiply, row, col)) for col in columns]
        result.append(sums if wide else [_pack(x, a_bits, shift) for x in sums])
    return result
