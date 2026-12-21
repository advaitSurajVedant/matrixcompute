"""Run after loading a W4A8 MatrixCompute AFI on an F2 instance."""
import argparse
import ctypes as ct
import sys
from contextlib import contextmanager

from host import matrix

PAGE = 4096
APP_PF, BAR0 = 0, 0


def checked(func, *args):
    rc = func(*args)
    if rc:
        raise OSError(f"{func.__name__} returned {rc}")


@contextmanager
def open_card(slot):
    sdk = ct.CDLL("libfpga_mgmt.so")
    checked(sdk.fpga_pci_init)
    bar = ct.c_int(-1)
    checked(sdk.fpga_pci_attach, slot, APP_PF, BAR0, 0, ct.byref(bar))

    def read32(offset):
        value = ct.c_uint32()
        checked(sdk.fpga_pci_peek, bar, ct.c_uint64(offset), ct.byref(value))
        return value.value

    def write32(offset, value):
        checked(sdk.fpga_pci_poke, bar, ct.c_uint64(offset), ct.c_uint32(value))

    try:
        va, pa = ct.c_uint64(), ct.c_uint64()
        checked(sdk.fpga_dma_mem_map_anon, ct.c_size_t(PAGE), ct.byref(va), ct.byref(pa))
        try:
            if not pa.value or pa.value % PAGE:
                raise RuntimeError("No usable page frame. Check SDK and pagemap permissions.")
            yield read32, write32, va.value, pa.value
        finally:
            checked(sdk.fpga_dma_mem_unmap, ct.byref(va), ct.c_size_t(PAGE))
    finally:
        checked(sdk.fpga_pci_detach, bar)


def run(read32, write32, va, pa):
    fmt = read32(matrix.FORMAT)
    if fmt & 0xffffff != 0x041008 or fmt >> 24 > 2:
        raise RuntimeError(f"Expected a W4A8 MatrixCompute AFI, got FORMAT={fmt:#x}")
    a, b, m, n, k = matrix.prepare([[1, -2, 3], [4, -5, 6]],
                                    [[1, -2], [3, 4], [5, -6]])
    sa, sb, sc = matrix.buffer_sizes(m, n, k, bits=8, b_bits=4, wide=True)
    if sa + sb + sc > PAGE:
        raise ValueError("Demo buffers must fit in one physical page")
    ct.memmove(va, a + b, sa + sb)
    ct.memset(va + sa + sb, 0xa5, sc)
    matrix.submit(read32, write32, pa, pa + sa, pa + sa + sb, m, n, k,
                  bits=8, b_bits=4, wide=True)

    while True:
        try:
            matrix.wait(read32, timeout_s=5)
            break
        except (TimeoutError, KeyboardInterrupt):
            print("DMA still active. Keeping the page mapped until completion.", file=sys.stderr)

    output = ct.string_at(va + sa + sb, sc)
    c = matrix.unpack_output(output, m, n, bits=8, wide=True)
    print(f"core={fmt >> 24}  C = {[c[:2], c[2:]]}")
    if c != [10, -28, 19, -64]:
        raise RuntimeError("PCIM result mismatch")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--slot", type=int, default=0)
    with open_card(parser.parse_args().slot) as card:
        run(*card)
