"""Check the actual RTL lookup constants and a bit-accurate model, using Python 3.
No third-party modules. For clocked RTL simulation use tb_log8_product.sv.
"""
import math
import random
import re
from pathlib import Path

if not __debug__:
    raise SystemExit('Please run with assertions enabled, without -O.')

rtl = (Path(__file__).resolve().parents[1] / 'rtl' / 'legacy' / 'log8_product.sv').read_text(encoding='ascii')
logs, exp = {0:127}, {}
for line in rtl.splitlines():
    if m := re.search(r"4'h([0-9a-f]): exp2_q14 = 15'd(\d+);", line):
        key, value = m.groups()
        assert int(key, 16) not in exp
        exp[int(key, 16)] = int(value)
    if m := re.search(r"(8'd.*?): log_magnitude = 7'd(\d+);", line):
        for index in re.findall(r"8'd(\d+)", m[1]):
            assert int(index) not in logs
            logs[int(index)] = int(m[2])

assert len(logs) == 129 and len(exp) == 16
for x in range(1, 129):
    assert logs[x] == math.floor(16*math.log2(x)+0.5)
for f in range(16):
    assert exp[f] == math.floor((2**(f/16))*16384)


def encode(x):
    return ((x < 0) << 7) | logs[abs(x)]


def reconstructed(q, negative):
    mant = exp[q & 15]
    shifted = (mant << 1) >> (14 - (q >> 4))
    whole, guard = shifted >> 1, shifted & 1
    flipped = whole ^ (65535 if negative else 0)
    bits = (flipped + (guard ^ negative)) & 65535
    return bits - 65536 if bits & 32768 else bits


def multiply(a, b):
    qa, qb = a & 127, b & 127
    if qa > 112 or qb > 112:
        return 0
    return reconstructed(qa+qb, (a ^ b) >> 7)


def reference(a, b):
    def real(x):
        q = x & 127
        if q > 112:
            return 0
        return (-1 if x >= 128 else 1) * 2**(q/16)
    xy = real(a)*real(b)
    return (1 if xy >= 0 else -1) * math.floor(abs(xy)+0.5)


for q in range(225):
    for sign in (0, 1):
        assert reconstructed(q, sign) == (-1)**sign * math.floor(2**(q/16)+0.5)
for a in range(256):
    for b in range(256):
        assert multiply(a, b) == reference(a, b), (a,b)
print("PASS: all lookup entries, 225 log sums, 65536 raw code pairs.")

errors, relative = [], []
worst = (0, 0, 0, 0, 0)
for a in range(-128, 128):
    for b in range(-128, 128):
        result = multiply(encode(a), encode(b))
        target = a*b
        if not target:
            assert result == 0
        error = abs(result-target)
        errors.append(error)
        if target:
            relative.append(error/abs(target))
        if error > worst[0]:
            worst = (error, a, b, result, target)
print("INT8 pair count:", len(errors), "Exact results:", errors.count(0))
print("Mean absolute error:", sum(errors)/len(errors))
print("Mean absolute percentage error, nonzero products:", 100*sum(relative)/len(relative))
print("Max absolute percentage error, nonzero products:", 100*max(relative))
print("Worst absolute error (error, a, b, result, exact):", worst)
for a, b in [(-10,10),(-128,-128),(127,127),(64,8),(0,-128)]:
    print(f"{a} * {b}: {multiply(encode(a),encode(b))} (exact {a*b})")

def tiled(a, b, p):
    """Broadcast P pairs per k into P**2 lanes, with encoded tail padding."""
    n = len(a)
    assert 1 <= n <= 4096 and p > 0
    c = [[0] * n for _ in range(n)]
    for r in range(0, n, p):
        for s in range(0, n, p):
            acc = [0] * (p*p)
            for k in range(n):
                col = [encode(a[i][k]) if i < n else 0x7f for i in range(r, r+p)]
                row = [encode(b[k][j]) if j < n else 0x7f for j in range(s, s+p)]
                for i, av in enumerate(col):
                    for j, bv in enumerate(row):
                        acc[i*p+j] += multiply(av, bv)
            for i in range(p):
                for j in range(p):
                    if r+i < n and s+j < n:
                        c[r+i][s+j] = acc[i*p+j]
                    else:
                        assert acc[i*p+j] == 0
    return c


assert tiled([[1,2],[4,-2]], [[2,-1],[4,8]], 2) == [[10,15],[0,-20]]
rng = random.Random(42)
for n in [1, 2, 3, 4, 5, 8, 9, 17]:
    a, b = [[[rng.randint(-128,127) for _ in range(n)] for _ in range(n)]
            for _ in range(2)]
    expected = [[sum(reference(encode(a[i][k]), encode(b[k][j]))
                     for k in range(n)) for j in range(n)] for i in range(n)]
    for p in [1, 2, 4, 8]:
        assert tiled(a, b, p) == expected, (n,p)
assert 4096 * multiply(encode(-128), encode(-128)) == 67108864
print("PASS: tiled model, 32 shape combinations, padded edges, worst-case N=4096 bound.")
