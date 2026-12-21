"""CPU helpers for the matrix processor. Callers own DMA mapping and synchronization."""

import math
import struct
import time

TILE = 8
CONTROL, STATUS = 0x00, 0x04
START = 1
BUSY, DONE, ERROR, CORE_PRESENT = 1, 2, 4, 8


def _tiles(length):
    if type(length) is not int or not 1 <= length <= 4096:
        raise ValueError("Each matrix dimension must be an integer in 1..4096")
    return (length + TILE - 1) // TILE


def buffer_sizes(m, n, k):
    """Return the padded byte lengths of A[m,k], B[k,n] and C[m,n]."""
    tm, tn, tk = _tiles(m), _tiles(n), _tiles(k)
    return tm * tk * 64, tk * tn * 64, tm * tn * 256


def _tile_rows(rows, cols):
    """Yield the flat and tiled element offsets and valid width of each tile row."""
    tile_start = 0
    for top in range(0, rows, TILE):
        for left in range(0, cols, TILE):
            width = min(TILE, cols - left)
            for i in range(min(TILE, rows - top)):
                yield (top + i) * cols + left, tile_start + i * TILE, width
            tile_start += TILE * TILE


def pack_input(data: bytes, rows, cols, pad=0) -> bytes:
    """Pack flat row-major bytes. Set pad to the operand format's zero encoding."""
    size = _tiles(rows) * _tiles(cols) * 64
    if len(data) != rows * cols:
        raise ValueError("Expected exactly one byte per input element")
    result = bytearray([pad]) * size
    for flat, tiled, width in _tile_rows(rows, cols):
        result[tiled:tiled + width] = data[flat:flat + width]
    return bytes(result)


def unpack_output(data: bytes, rows, cols) -> list[int]:
    """Crop the tiled result and return flat row-major signed 32-bit values."""
    if len(data) != _tiles(rows) * _tiles(cols) * 256:
        raise ValueError("Expected 256 bytes per output tile")
    result = [0] * (rows * cols)
    for flat, tiled, width in _tile_rows(rows, cols):
        result[flat:flat + width] = struct.unpack_from(f"<{width}i", data, tiled * 4)
    return result


def submit(read32, write32, a_addr, b_addr, c_addr, m, n, k):
    """Start one job with ordered read32(offset) and write32(offset, value) callbacks.

    Pass DMA byte addresses. Make inputs visible to the device before calling
    and keep all three buffers mapped until the device stops using them.
    """
    sizes = buffer_sizes(m, n, k)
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
    for offset, address in zip((0x08, 0x10, 0x18), addresses):
        write32(offset, address & 0xFFFFFFFF)
        write32(offset + 4, address >> 32)
    write32(0x20, m)
    write32(0x24, n)
    write32(0x28, k)
    write32(CONTROL, START)


def wait(read32, timeout_s=1.0):
    """Poll for completion. A timeout leaves the job and its DMA buffers live."""
    if not math.isfinite(timeout_s) or timeout_s < 0:
        raise ValueError("Expected a finite, nonnegative timeout")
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
        time.sleep(min(0.001, remaining))
