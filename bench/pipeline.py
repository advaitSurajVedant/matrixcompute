"""Compare a shared DMA port with independent reads and writes for W4A8.

Full INT32 output tiles stream across jobs with independent fetch, issue and
writeback. No reuse, one issue per clock, one C bank
reserved from first issue until its last write. Excludes startup, fencing,
arbitration and extra latency. Use make profile for measured RTL timing.
"""

import argparse


def ceil_div(n, d):
    return (n + d - 1) // d


def interval(k, digits, beat, drain, banks, shared=False):
    """Lower bound on a fixed initiation interval in clocks per output tile."""
    issue = k * digits
    load = ceil_div(k, 16) * 6 * beat
    write = 16 * beat
    # One array drains its last products before starting another tile.
    reserve = issue + drain + write
    traffic = load + write if shared else max(load, write)
    return max(issue + drain, traffic, ceil_div(reserve, banks))


def coverage(k, digits, pairs):
    """Minimum issue clocks in any run of ready pairs, including short K tails."""
    per_tile = ceil_div(k, 16)
    tiles, extra = divmod(pairs, per_tile)
    tail = k - (per_tile - 1) * 16
    partial = tail + (extra - 1) * 16 if extra else 0
    return (tiles * k + partial) * digits


def required_pairs(k, digits, gap):
    """Ready FIFO entries needed to bridge an isolated gap in pair arrivals."""
    per_tile = ceil_div(k, 16)
    tiles, extra = divmod(ceil_div(gap, digits), k)
    tail = k - (per_tile - 1) * 16
    partial = 1 + ceil_div(max(0, extra - tail), 16) if extra else 0
    return tiles * per_tile + partial


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--k", type=int, default=64)
    parser.add_argument("--gap", type=int, default=128, help="clocks without a new pair")
    args = parser.parse_args()
    k = args.k
    if not 1 <= k <= 2097151 or args.gap < 0:
        parser.error("Expected K in 1..2097151 and a nonnegative gap")

    print(f"K={k}, 16x16 W4A8, wide output, steady-state lower bounds")
    print("Fixed interval in clocks/tile by C bank count (1024 bytes per bank)")
    print("issues/K  clocks/beat  drain   shared/2   split/1   split/2   split/4")
    for digits in (1, 2):
        for beat in (4, 1):
            for drain in (3, 6, 10):
                shared = interval(k, digits, beat, drain, 2, shared=True)
                times = [interval(k, digits, beat, drain, n) for n in (1, 2, 4)]
                print(f"{digits:8} {beat:12} {drain:6} {shared:10} {times[0]:9} {times[1]:9} {times[2]:9}")

    print("\nIssue clocks buffered by full FIFO entries (384 bytes each, active pair excluded)")
    print(f"issues/K   1 pair   2 pairs   4 pairs   8 pairs   pairs for {args.gap} clocks")
    for digits in (1, 2):
        times = [coverage(k, digits, n) for n in (1, 2, 4, 8)]
        needed = required_pairs(k, digits, args.gap)
        print(f"{digits:8} {times[0]:8} {times[1]:9} {times[2]:9} {times[3]:9} {needed:8}")
    print("A FIFO can cover isolated gaps only if DMA can replenish it.")


if __name__ == "__main__":
    main()
