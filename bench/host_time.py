"""Time Python W4A8 helpers with mock registers. Excludes actual MMIO and DMA."""
from statistics import median
from timeit import repeat

from host.matrix import pack_input, submit, unpack_output, wait


def main():
    regs = {4: 8, 48: (4 << 16) | (16 << 8) | 8}
    a, b, c = [1]*(17*35), [-3]*(35*33), bytes(6144)

    def send():
        submit(regs.__getitem__, regs.__setitem__, 4096, 8192, 12288, 17, 33, 35, wide=True)

    def poll(spins):
        responses = iter((9, 10))
        wait(lambda _: next(responses), spin_reads=spins)

    for stage, action in (
        ("pack A", lambda: pack_input(a, 17, 35, 8)),
        ("pack B", lambda: pack_input(b, 35, 33, 4)),
        ("mock submit", send),
        ("mock busy then done", lambda: poll(0)),
        ("mock busy then done, one retry", lambda: poll(1)),
        ("unpack INT32", lambda: unpack_output(c, 17, 33, wide=True)),
    ):
        print(f"{stage:32} {median(repeat(action, number=20, repeat=7))*50000:9.2f} us")


if __name__ == "__main__":
    main()
