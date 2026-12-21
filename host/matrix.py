"""CPU helpers for the matrix processor. Callers own DMA mapping and synchronization."""

import math
import operator
import struct
import time
from typing import NamedTuple

TILE = 16
A_BITS, B_BITS = 8, 4
CONTROL, STATUS, FLAGS, FORMAT = 0x00, 0x04, 0x2C, 0x30
START = 1
BUSY, DONE, ERROR, CORE_PRESENT = 1, 2, 4, 8


def _tiles(length):
    if type(length) is not int or not 0 < length < 1 << 32:
        raise ValueError("Each matrix dimension must be a positive uint32")
    return (length + TILE - 1) // TILE


def _tile_bytes(bits, wide=False):
    if type(bits) is not int or bits not in (4, 8) or type(wide) is not bool:
        raise ValueError("Expected bits=4 or 8 and a boolean wide flag")
    return TILE * TILE * (32 if wide else bits) // 8


class PackedJob(NamedTuple):
    """Tiled operands and logical M, N, K for one CPU command."""
    a: bytes
    b: bytes
    m: int
    n: int
    k: int


def prepare(a, b, a_bits=A_BITS, b_bits=B_BITS):
    """Validate two rectangular row sequences before packing any DMA data."""
    if not len(a) or not len(b) or not len(a[0]) or not len(b[0]):
        raise ValueError("Both matrices must be nonempty")
    m, k, n = len(a), len(a[0]), len(b[0])
    if any(len(row) != k for row in a) or any(len(row) != n for row in b):
        raise ValueError("Ragged matrix rows")
    if k != len(b):
        raise ValueError(f"Inner dimensions differ: {k} columns of A and {len(b)} rows of B")
    a_data = pack_input([x for row in a for x in row], m, k, bits=a_bits)
    b_data = pack_input([x for row in b for x in row], k, n, bits=b_bits)
    return PackedJob(a_data, b_data, m, n, k)


def buffer_sizes(m, n, k, bits=A_BITS, wide=False, b_bits=B_BITS):
    """Return the padded byte lengths of A[m,k], B[k,n] and C[m,n]."""
    tm, tn, tk = _tiles(m), _tiles(n), _tiles(k)
    sizes = (tm * tk * _tile_bytes(bits),
             tk * tn * _tile_bytes(bits if b_bits is None else b_bits),
             tm * tn * _tile_bytes(bits, wide))
    if max(sizes) > 1 << 64:
        raise ValueError("Padded buffer exceeds the 64-bit address space")
    return sizes


def _tile_rows(rows, cols):
    """Yield the flat and tiled element offsets and valid width of each tile row."""
    tile_start = 0
    for top in range(0, rows, TILE):
        for left in range(0, cols, TILE):
            width = min(TILE, cols - left)
            for i in range(min(TILE, rows - top)):
                yield (top + i) * cols + left, tile_start + i * TILE, width
            tile_start += TILE * TILE


def pack_input(data, rows, cols, bits=A_BITS) -> bytes:
    """Tile flat signed integers, pad with zero, and place the first INT4 low."""
    size = _tiles(rows) * _tiles(cols) * _tile_bytes(bits)
    if len(data) != rows * cols:
        raise ValueError("Expected one signed integer per input element")
    result = bytearray(size)
    limit = 1 << (bits - 1)
    for flat, tiled, width in _tile_rows(rows, cols):
        for j in range(width):
            value = operator.index(data[flat + j])
            if not -limit <= value < limit:
                raise ValueError(f"Element {flat + j} lies outside signed INT{bits}")
            if bits == 4:
                result[(tiled + j) // 2] |= (value & 15) << (4 * (j % 2))
            else:
                result[tiled + j] = value & 255
    return bytes(result)


def unpack_output(data: bytes, rows, cols, bits=A_BITS, wide=False) -> list[int]:
    """Crop C to flat signed values. Wide jobs return little-endian INT32."""
    if len(data) != _tiles(rows) * _tiles(cols) * _tile_bytes(bits, wide):
        raise ValueError("Result length does not match the padded matrix and format")
    result = [0] * (rows * cols)
    for flat, tiled, width in _tile_rows(rows, cols):
        if wide:
            result[flat:flat + width] = struct.unpack_from(f"<{width}i", data, tiled * 4)
        elif bits == 8:
            result[flat:flat + width] = struct.unpack_from(f"<{width}b", data, tiled)
        else:
            for j in range(width):
                raw = (data[(tiled + j) // 2] >> (4 * (j % 2))) & 15
                result[flat + j] = raw - 16 if raw >= 8 else raw
    return result


def submit(read32, write32, a_addr, b_addr, c_addr, m, n, k, bits=A_BITS, wide=False,
           b_bits=B_BITS, shift=0):
    """Start one job with ordered read32(offset) and write32(offset, value) callbacks.

    Pass DMA byte addresses. Make inputs visible to the device before calling
    and keep all three buffers mapped until the device stops using them.
    """
    sizes = buffer_sizes(m, n, k, bits, wide, b_bits)
    if type(shift) is not int or not 0 <= shift <= 31:
        raise ValueError("Shift must be between 0 and 31")
    if k > (0x7fffffff >> (bits + b_bits - 2)):
        raise ValueError("K exceeds the safe INT32 accumulation bound")
    addresses = (a_addr, b_addr, c_addr)
    for base, size in zip(addresses, sizes):
        if type(base) is not int or base < 0 or base % 64 or base + size > 1 << 64:
            raise ValueError("Each DMA range must be 64-byte aligned and fit in 64 bits")
    for base, size in zip(addresses[:2], sizes[:2]):
        if base < c_addr + sizes[2] and c_addr < base + size:
            raise ValueError("Output buffer overlaps an input buffer")

    status = read32(STATUS)
    if status & BUSY:
        raise RuntimeError("Matrix processor is busy")
    if not status & CORE_PRESENT:
        raise RuntimeError("Multiply stage is absent")
    fmt = read32(FORMAT)
    width_b = (fmt >> 16) & 0xff
    if (fmt & 0xffff) != ((TILE << 8) | bits) or width_b != b_bits:
        raise RuntimeError("Processor format differs from the requested tile size or precision")
    for offset, address in zip((0x08, 0x10, 0x18), addresses):
        write32(offset, address & 0xFFFFFFFF)
        write32(offset + 4, address >> 32)
    write32(0x20, m)
    write32(0x24, n)
    write32(0x28, k)
    write32(FLAGS, (shift << 1) | int(wide))
    write32(CONTROL, START)


def wait(read32, timeout_s=60.0, *, spin_reads=0):
    """Poll for completion, retrying spin_reads times before sleeping.

    A software timeout does not cancel the job. After a timeout or fault, keep
    DMA mappings live until the device is quiescent before reusing any buffers.
    """
    if not math.isfinite(timeout_s) or timeout_s < 0:
        raise ValueError("Expected a finite, nonnegative timeout")
    if type(spin_reads) is not int or spin_reads < 0:
        raise ValueError("Expected a nonnegative integer spin count")
    deadline = time.monotonic() + timeout_s
    while True:
        status = read32(STATUS)
        if status & ERROR:
            raise RuntimeError(f"Matrix processor fault {(status >> 4) & 0xF}")
        if status & DONE:
            return
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise TimeoutError("Matrix processor did not complete in time")
        if spin_reads:
            spin_reads -= 1
        else:
            time.sleep(min(0.001, remaining))
