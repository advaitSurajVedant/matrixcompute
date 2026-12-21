import struct
import unittest

from host.matrix import buffer_sizes, pack_input, submit, unpack_output, wait


class HostInterface(unittest.TestCase):
    def test_buffer_sizes(self):
        self.assertEqual(buffer_sizes(9, 17, 1), (128, 192, 1536))
        self.assertEqual(buffer_sizes(4096, 4096, 4096), (1 << 24, 1 << 24, 1 << 26))

    def test_tiled_order_padding_and_crop(self):
        raw = bytes(range(90))
        packed = pack_input(raw, 9, 10, pad=0x7F)
        self.assertEqual(len(packed), 256)
        self.assertEqual(packed[:8], raw[:8])
        self.assertEqual(packed[56:64], raw[70:78])
        self.assertEqual(packed[64:72], raw[8:10] + b"\x7f" * 6)
        self.assertEqual(packed[128:136], raw[80:88])
        self.assertEqual(packed[192:], raw[88:90] + b"\x7f" * 62)

        result = struct.pack("<256i", *(x - 65 for x in packed))
        self.assertEqual(unpack_output(result, 9, 10), [x - 65 for x in raw])
        self.assertEqual(unpack_output(b"\x00\x00\x00\x80" + bytes(252), 1, 1), [-2147483648])

    def test_bad_formats(self):
        for dim in (0, 4097, 1.5):
            with self.assertRaises(ValueError):
                buffer_sizes(1, dim, 1)
        with self.assertRaises(ValueError):
            pack_input(b"", 1, 1)
        with self.assertRaises(ValueError):
            unpack_output(bytes(4), 1, 1)

    def test_register_order(self):
        writes = []
        submit(lambda off: 0x0A, lambda *pair: writes.append(pair),
               0x100000040, 0x200000080, 0x3000000C0, 9, 17, 1)
        self.assertEqual(writes, [
            (0x08, 64), (0x0C, 1), (0x10, 128), (0x14, 2), (0x18, 192), (0x1C, 3),
            (0x20, 9), (0x24, 17), (0x28, 1), (0x00, 1),
        ])

    def test_ranges_and_rejections(self):
        end = 1 << 64
        for address in (-64, 1, 64, 128, end - 192, end):
            with self.assertRaises(ValueError):
                submit(lambda off: 8, self.fail, 0, 128, address, 9, 1, 1)
        # Both inputs can use the same memory. C ends at the last 64-bit byte.
        submit(lambda off: 8, lambda *_: None, 64, 64, end - 256, 1, 1, 1)
        for status in (0, 9):
            with self.assertRaises(RuntimeError):
                submit(lambda off: status, self.fail, 0, 64, 128, 1, 1, 1)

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
