import ctypes as ct
import struct
import unittest

from host.matrix import buffer_sizes, pack_input, prepare, submit, unpack_output, wait


class HostInterface(unittest.TestCase):
    @staticmethod
    def read(offset):
        return {0x04: 0x0A, 0x30: 0x041008}[offset]

    def test_buffer_sizes(self):
        self.assertEqual(buffer_sizes(17, 33, 1), (512, 384, 1536))
        self.assertEqual(buffer_sizes(17, 33, 1, 8, True, 8), (512, 768, 6144))
        self.assertEqual(buffer_sizes(4097, 1, 1), (257 * 256, 128, 257 * 256))
        self.assertEqual(buffer_sizes(1, 1, 0xFFFFFFFF), (1 << 36, 1 << 35, 256))
        with self.assertRaises(ValueError):
            buffer_sizes(0xFFFFFFFF, 0xFFFFFFFF, 1, wide=True)

    def test_nibbles_and_tile_order(self):
        raw = [0] * (17 * 19)
        raw[:4] = [-8, 7, -1, 0]
        raw[16:19] = [2, -3, -7]
        raw[16 * 19] = 5
        raw[-1] = -2
        packed = pack_input(raw, 17, 19, bits=4)
        expected = bytearray(512)
        expected[:2] = b"\x78\x0f"
        expected[128:130] = b"\xd2\x09"
        expected[256] = 5
        expected[385] = 14
        self.assertEqual(packed, expected)
        self.assertEqual(unpack_output(packed, 17, 19, bits=4), raw)

    def test_round_trip(self):
        for bits in (4, 8):
            for rows, cols in [(1, 1), (16, 16), (17, 31), (33, 5), (1, 4099)]:
                raw = [x % (1 << bits) - (1 << (bits - 1)) for x in range(rows * cols)]
                packed = pack_input(raw, rows, cols, bits)
                self.assertEqual(len(packed), buffer_sizes(rows, cols, 1, bits)[2])
                self.assertEqual(unpack_output(packed, rows, cols, bits), raw)

    def test_wide_signed_crop(self):
        result = bytearray(2048)
        struct.pack_into("<i", result, 0, -2147483648)
        struct.pack_into("<i", result, 1024, 2147483647)
        expected = [-2147483648] + [0] * 15 + [2147483647]
        for bits in (4, 8):
            self.assertEqual(unpack_output(result, 1, 17, bits, wide=True), expected)

    def test_bad_formats(self):
        for dim in (0, 1 << 32, 1.5):
            with self.assertRaises(ValueError):
                buffer_sizes(1, dim, 1)
        for value, bits in [(-9, 4), (8, 4), (-129, 8), (128, 8), (0, 16)]:
            with self.assertRaises(ValueError):
                pack_input([value], 1, 1, bits)
        with self.assertRaises(ValueError):
            pack_input(b"", 1, 1)
        with self.assertRaises(ValueError):
            unpack_output(bytes(4), 1, 1)

    def test_rectangles(self):
        a = [[1]*35 for _ in range(17)]
        b = [[-2]*33 for _ in range(35)]
        job = prepare(a, b)
        self.assertEqual((job.m, job.n, job.k), (17, 33, 35))
        self.assertEqual((len(job.a), len(job.b)), (1536, 1152))
        with self.assertRaisesRegex(ValueError, "Inner dimensions"):
            prepare(a, b[:-1])
        with self.assertRaisesRegex(ValueError, "Ragged"):
            prepare([[1], [1, 2]], [[-1]])
        with self.assertRaises(ValueError):
            prepare([], b)

    def test_default_job_matches_processor(self):
        job = prepare([[127, -128]], [[-8], [7]])
        sa, sb, sc = buffer_sizes(job.m, job.n, job.k)
        self.assertEqual((sa, sb, sc), (len(job.a), len(job.b), 256))
        self.assertEqual(job.a[:2], b"\x7f\x80")
        self.assertEqual((job.b[0], job.b[8]), (8, 7))
        regs = {}
        submit(self.read, regs.__setitem__, 0, sa, sa+sb, job.m, job.n, job.k)
        self.assertEqual((regs[0x2C], regs[0x00]), (0, 1))
        self.assertEqual(unpack_output(b"\x80" + bytes(sc-1), 1, 1), [-128])

    def test_mixed_width_command(self):
        self.assertEqual(buffer_sizes(17, 33, 35, 8, True, 4), (1536, 1152, 6144))
        registers = {4: 10, 0x30: 0x01041008}
        rw = registers.__getitem__, registers.__setitem__
        submit(*rw, 0, 0x1000, 0x2000, 17, 33, 35, bits=8, b_bits=4, shift=5)
        self.assertEqual(registers[0x2c], 10)
        for bits, shift, k in [(8, 0, 1), (4, 32, 1), (4, 0, 2097152)]:
            with self.assertRaises((RuntimeError, ValueError)):
                submit(*rw, 0, 0x1000, 0x2000, 1, 1, k, bits=8, b_bits=bits, shift=shift)

    def test_register_order(self):
        writes = []
        submit(self.read, lambda *pair: writes.append(pair),
               0x100000040, 0x200000080, 0x3000000C0, 9, 17, 4097, wide=True)
        self.assertEqual(writes, [
            (0x08, 64), (0x0C, 1), (0x10, 128), (0x14, 2), (0x18, 192), (0x1C, 3),
            (0x20, 9), (0x24, 17), (0x28, 4097), (0x2C, 1), (0x00, 1),
        ])

    def test_packed_c_can_feed_next_a(self):
        for bits in (4, 8):
            read = {0x04: 10, 0x30: (4 << 16) | 0x1000 | bits}.__getitem__
            registers = {}
            write = registers.__setitem__
            submit(read, write, 0, 0x1000, 0x2000, 17, 19, 5, bits)
            wait(read)
            self.assertEqual(registers[0x2C], 0)
            output = registers[0x18]
            submit(read, write, output, 0x3000, 0x4000, 17, 3, 19, bits)
            self.assertEqual(registers[0x08], 0x2000)
            self.assertEqual(buffer_sizes(17, 19, 5, bits)[2], buffer_sizes(17, 3, 19, bits)[0])

    def test_ranges_and_rejections(self):
        end = 1 << 64
        for address in (-64, 1, 64, 128, end - 64, end):
            with self.assertRaises(ValueError):
                submit(self.read, self.fail, 0, 128, address, 9, 1, 1)
        # Both inputs can use the same memory. C ends at the last 64-bit byte.
        submit(self.read, lambda *_: None, 64, 64, end - 256, 1, 1, 1)
        for status in (0, 9):
            with self.assertRaises(RuntimeError):
                submit(lambda off: status, self.fail, 0, 128, 256, 1, 1, 1)
        with self.assertRaisesRegex(RuntimeError, "format"):
            submit(self.read, self.fail, 0, 256, 512, 1, 1, 1, bits=4)

    def test_f2_demo_uses_device_addresses(self):
        from fpga.aws import demo

        page = ct.create_string_buffer(demo.PAGE)
        device = 0x100000000
        regs = {0x04: 8, 0x30: 0x041008}

        def write(offset, value):
            regs[offset] = value
            if offset != 0:
                return
            self.assertEqual(value, 1)
            bases = [regs[i] | (regs[i+4] << 32) for i in (8, 16, 24)]
            self.assertEqual(bases, [device, device+256, device+384])
            self.assertEqual([regs[i] for i in (32, 36, 40, 44)], [2, 2, 3, 1])
            self.assertEqual(page.raw[:3], b"\x01\xfe\x03")
            self.assertEqual(page.raw[256:280:8], b"\xe1\x43\xa5")
            struct.pack_into("<ii", page, 384, 10, -28)
            struct.pack_into("<ii", page, 384+64, 19, -64)
            regs[0x04] = 10

        demo.run(regs.__getitem__, write, ct.addressof(page), device)
        self.assertEqual(regs[0x04], 10)

    def test_bounded_poll(self):
        from unittest.mock import patch
        states = iter((9, 9, 9, 10))
        with patch("host.matrix.time.sleep") as sleep:
            wait(lambda _: next(states), spin_reads=2)
            sleep.assert_called_once_with(0.001)
        with self.assertRaises(ValueError):
            wait(lambda _: 10, spin_reads=-1)
        with self.assertRaises(TimeoutError):
            wait(lambda _: 9, timeout_s=0, spin_reads=2)

    def test_poll(self):
        states = iter((9, 9, 10))

        def read(offset):
            self.assertEqual(offset, 0x04)
            return next(states)

        wait(read)
        with self.assertRaisesRegex(RuntimeError, "fault 3"):
            wait(lambda off: 0x3C)
        with self.assertRaises(TimeoutError):
            wait(lambda off: 9, timeout_s=0)
        with self.assertRaises(ValueError):
            wait(lambda off: 9, timeout_s=float("inf"))


if __name__ == "__main__":
    unittest.main()
