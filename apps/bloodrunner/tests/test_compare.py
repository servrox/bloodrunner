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
                 snapshots=[dict(gpu="fixture", driver="fixture")],
                 samples=[dict(output_sha256="output") for _ in range(3)],
                 summary=dict(ttft_ms=10, total_ms=500, prefill_tps=100,
                              decode_tps=20, mtp_percent=None))
            for name in ("stock", "patched", "bloodrunner")
        ]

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
