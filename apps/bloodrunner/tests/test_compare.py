import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from compare import compare, confirm
from copy import deepcopy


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

    def pairs(self):
        pair = deepcopy(self.rows[1:])
        for row in pair:
            row.update(revision="test", launch=dict(pair="a", released=True, exit_code=0,
                       order="patched,bloodrunner", profile={"cache": 2048}, preset="reference",
                       replay=False, shards=["a","b"], supervisor_sha256="supervisor",
                       vocab_sha256="vocab", kernels="flags"))
        for sample in pair[1]["samples"]:
            sample["decode_tps"] = 21
        reverse = deepcopy(pair[::-1])
        for row in reverse:
            row["launch"].update(pair="b", order="bloodrunner,patched")
        return [pair, reverse]

    def test_repeatability(self):
        pairs = self.pairs()
        self.assertIn("gate passed", confirm(pairs))
        for key, value in (("ttft_ms", 11), ("total_ms", 530), ("decode_tps", 20.8)):
            pairs = self.pairs()
            for sample in pairs[1][0]["samples"]:
                sample[key] = value
            self.assertIn("Inconclusive", confirm(pairs))
        pairs = self.pairs()
        pairs[1][0]["samples"][0]["decode_tps"] = 25
        self.assertIn("Inconclusive", confirm(pairs))

    def test_reject_reused_or_mismatched_runs(self):
        pairs = self.pairs()
        for row in pairs[1]:
            row["launch"]["pair"] = "a"
        with self.assertRaisesRegex(ValueError, "Duplicate run"):
            confirm(pairs)

        for key, value in (("pair", "different"), ("profile", {"cache": 256}), ("released", False),
                           ("shards", ["a","c"]), ("order", "patched,bloodrunner")):
            with self.subTest(key=key):
                pairs = self.pairs()
                pairs[1][1]["launch"][key] = value
                with self.assertRaises(ValueError):
                    confirm(pairs)

    def test_trace(self):
        pairs = self.pairs()
        for pair in pairs:
            for row in pair:
                row["gpu_trace"] = [
                    dict(sample=i, phase=phase, sm_mhz="1600", watts="98.25", power_cap="Active")
                    for i in (1, 2, 3) for phase in ("prefill", "decode")
                ]
        self.assertIn("gate passed", confirm(pairs))
        self.assertIn("power_cap", compare(pairs[0]))
        for point in pairs[0][1]["gpu_trace"]:
            point["sm_mhz"] = "1900"
        self.assertIn("clock mismatch", confirm(pairs))
        self.assertIn("Inconclusive", confirm(pairs))
        pairs[0][1]["gpu_trace"].pop()
        with self.assertRaises(ValueError):
            confirm(pairs)
        del pairs[0][1]["gpu_trace"]
        with self.assertRaises(ValueError):
            confirm(pairs)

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
