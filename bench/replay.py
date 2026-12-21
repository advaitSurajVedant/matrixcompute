"""Replay host-packed matrices through the AXI ports and verify every output bit."""
import random
from pathlib import Path

from host import golden, matrix


def cases(a_bits, b_bits, extra=0, seed=42):
    a_min, b_min = -(1 << (a_bits - 1)), -(1 << (b_bits - 1))
    yield [[1], [-1]], [[1, -1]], False, 1
    yield [[a_min], [-a_min-1]], [[b_min, -b_min-1]], False, 0
    yield [[0] * 16], [[b_min]] * 16, True, 0
    if a_bits == 8:
        yield [[35, -35, -35]], [[6], [3], [3]], True, 0
        if b_bits == 4:
            yield [[-117] * 64], [[7]] * 64, True, 0
            yield [[35, -35, -35] * 64], [[6], [3], [3]] * 64, True, 0

    rng = random.Random(42)
    for m, k, n, wide, shift in [(1, 17, 7, False, 31), (16, 16, 16, True, 0),
                                  (17, 35, 33, True, 0), (19, 18, 5, False, 4)]:
        a = [[rng.randrange(a_min, -a_min) for _ in range(k)] for _ in range(m)]
        b = [[rng.randrange(b_min, -b_min) for _ in range(n)] for _ in range(k)]
        yield a, b, wide, shift

    rng = random.Random(seed)
    edges = (1, 2, 7, 15, 16, 17, 31, 32, 33)
    for _ in range(extra):
        m, k, n = rng.choices(edges, k=3)
        a = [[rng.randrange(a_min, -a_min) for _ in range(k)] for _ in range(m)]
        b = [[rng.randrange(b_min, -b_min) for _ in range(n)] for _ in range(k)]
        wide = bool(rng.getrandbits(1))
        yield a, b, wide, 0 if wide else rng.randrange(32)


def expected_beats(c, bits):
    # Encode independently of the host packer, including zero padding at the edges.
    mask = (1 << bits) - 1
    step = 512 // bits
    for i in range(0, len(c), 16):
        for j in range(0, len(c[0]), 16):
            tile = [0] * 256
            for r, row in enumerate(c[i:i+16]):
                tile[16*r:16*r+len(row[j:j+16])] = row[j:j+16]
            for index in range(0, 256, step):
                beat = tile[index:index+step]
                yield sum((value & mask) << (bits * n) for n, value in enumerate(beat))


def prepare(folder: Path, args):
    expected = []
    with (folder / "jobs.txt").open("w") as jobs, (folder / "inputs.hex").open("w") as inputs:
        for a, b, wide, shift in cases(args.a_bits, args.b_bits, args.extra_jobs, args.seed):
            job = matrix.prepare(a, b, args.a_bits, args.b_bits)
            print(job.m, job.n, job.k, (shift << 1) | wide, file=jobs)
            for raw in (job.a, job.b):
                for i in range(0, len(raw), 64):
                    print(raw[i:i+64][::-1].hex(), file=inputs)
            c = golden.matmul(a, b, a_bits=args.a_bits, b_bits=args.b_bits,
                              wide=wide, shift=shift, core=args.core)
            expected.append(list(expected_beats(c, 32 if wide else args.a_bits)))
    return expected


def check(folder: Path, expected):
    with (folder / "outputs.hex").open() as output:
        for job, words in enumerate(expected, 1):
            for i, want in enumerate(words):
                line = output.readline().strip()
                if not line or int(line, 16) != want:
                    raise SystemExit(f"Golden mismatch at job {job}, C beat {i} in {folder}\n"
                                     f"Expected {want:0128x}\nReceived {line or 'EOF'}")
        if output.read().strip():
            raise SystemExit("Unexpected data after the last C tile")
    print(f"PASS golden: {len(expected)} jobs, {sum(map(len, expected))} checked beats")
