import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from compare import compare


class Comparison(unittest.TestCase):
    def setUp(self):
        self.rows = [
            dict(candidate=name, context=32768, prompt_tokens=2048, output_tokens=128,
                 input_sha256="input", seed=77, engine_sha256="same",
                 snapshots=[dict(gpu="fixture", driver="fixture")] * 5,
                 samples=[dict(output_sha256="output", ttft_ms=10, total_ms=500, prefill_tps=100, decode_tps=20) for _ in range(3)],
                 summary=dict(ttft_ms=10, total_ms=500, prefill_tps=100,
                              decode_tps=20, mtp_percent=None))
            for name in ("stock", "patched", "bloodrunner")
        ]

    def test_pair_uses_raw_medians_and_signed_improvement(self):
        for sample, rate in zip(self.rows[2]["samples"], [22, 21, 100]):
            sample.update(decode_tps=rate, ttft_ms=9)
        report = compare(self.rows[1:][::-1])
        self.assertIn("decode_tps +10.00%", report)
        self.assertIn("ttft_ms +10.00%", report)
        self.assertNotIn("| stock |", report)

    def test_reject_incomplete_or_invalid_pairs(self):
        for rows in (self.rows[:2], self.rows[1:] * 2, self.rows[2:]):
            with self.assertRaises(ValueError):
                compare(rows)
        for value in (0, -1, float("nan"), None, True):
            self.rows[1]["samples"][0]["decode_tps"] = value
            with self.assertRaises(ValueError):
                compare(self.rows[1:])

    def test_weighted_acceptance(self):
        for sample, count in zip(self.rows[2]["samples"], [1, 1, 4]):
            sample.update(drafted=count, accepted=1)
        self.assertIn("20.00 | 50.00 |", compare(self.rows[1:]))

    def test_missing_telemetry(self):
        self.rows[1]["snapshots"] = []
        with self.assertRaises(ValueError):
            compare(self.rows[1:])

    def test_table(self):
        self.assertIn("| patched | 10.00 | 500.00 | 100.00 | 20.00 | — |", compare(self.rows))

    def test_mismatch(self):
        for key in ("context", "input_sha256", "engine_sha256", "candidate"):
            with self.subTest(key=key):
                with self.assertRaises(ValueError):
                    compare(self.rows[:2] + [dict(self.rows[2], **{key: "changed"})])

    def test_drift(self):
        self.rows[0]["samples"][1]["output_sha256"] = "changed"
        with self.assertRaises(ValueError):
            compare(self.rows)


if __name__ == "__main__":
    unittest.main()
