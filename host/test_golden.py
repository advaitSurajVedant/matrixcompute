import unittest

from host.golden import direct, matmul


class GoldenModel(unittest.TestCase):
    def test_logical_rectangles(self):
        a = [[1, -2, 3], [4, -5, 6]]
        b = [[1, -2], [3, 4], [5, -6]]
        for core in ("standard", "exact", "direct"):
            self.assertEqual(matmul(a, b, core=core), [[10, -28], [19, -64]])
            result = matmul([[1] * 35] * 17, [[-2] * 33] * 35, core=core)
            self.assertEqual(result, [[-70] * 33] * 17)

    def test_direct_rounding_and_cancellation(self):
        a, b = [[35, -35, -35]], [[6], [3], [3]]
        self.assertEqual(matmul(a, b), [[0]])
        self.assertEqual(matmul(a, b, core="exact"), [[0]])
        self.assertEqual(matmul(a, b, core="direct"), [[1]])
        self.assertEqual(direct(0, -8), 0)
        self.assertEqual(direct(-117, 7), -816)

    def test_w4a8_direct_bound(self):
        errors = [abs(direct(a, b) - a*b) for a in range(-128, 128) for b in range(-8, 8)]
        self.assertEqual(max(errors), 3)
        self.assertEqual(sum(e != 0 for e in errors), 934)

    def test_output_format(self):
        a = [[1], [-1], [127], [-128]]
        self.assertEqual(matmul(a, [[1]], shift=31), a)
        self.assertEqual(matmul(a, [[1]], wide=False, shift=1), [[1], [-1], [64], [-64]])
        self.assertEqual(matmul(a, [[7]], wide=False), [[7], [-7], [127], [-128]])
        self.assertEqual(matmul(a, [[7]], wide=False, shift=31), [[0]] * 4)
        self.assertEqual(matmul([[127, -127, 1]], [[7], [7], [1]], wide=False), [[1]])

    def test_mixed_extremes(self):
        for ab in (4, 8):
            for bb in (4, 8):
                a, b = -(1 << (ab - 1)), -(1 << (bb - 1))
                for core in ("standard", "exact", "direct"):
                    config = dict(a_bits=ab, b_bits=bb, core=core)
                    self.assertEqual(matmul([[a]], [[b]], **config), [[a * b]])
                    self.assertEqual(matmul([[a]], [[b]], wide=False, **config), [[-a-1]])

    def test_invalid_jobs(self):
        for a, b in [([], [[0]]), ([[1]], [[]]), ([[0], [0, 1]], [[1]]),
                     ([[0, 1]], [[0], []]), ([[0]], [[1], [2]]),
                     ([[128]], [[0]]), ([[0]], [[8]])]:
            with self.assertRaises(ValueError):
                matmul(a, b)
        for args in (dict(shift=32), dict(wide=1), dict(a_bits=16), dict(core="foo")):
            with self.assertRaises(ValueError):
                matmul([[0]], [[1]], **args)
        with self.assertRaisesRegex(ValueError, "INT32"):
            matmul([[0] * 131072], [[0]] * 131072, b_bits=8)


if __name__ == "__main__":
    unittest.main()
