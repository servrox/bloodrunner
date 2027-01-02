import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from compare import compare, confirm, select_trials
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

    def test_report_small_gains_and_tradeoffs(self):
        pairs = self.pairs()
        for pair in pairs:
            trial = next(row for row in pair if row["candidate"] == "bloodrunner")
            for sample in trial["samples"]:
                sample.update(decode_tps=20.1, ttft_ms=11, total_ms=530)
            trial["samples"][0]["decode_tps"] = 25
        report = confirm(pairs)
        self.assertIn("Paired decode change +0.50%", report)
        self.assertIn("TTFT +10.00%, total time +6.00%", report)
        self.assertIn("within sample spread", report)
        with self.assertRaises(ValueError):
            confirm(pairs[:1])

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
        self.assertIn("Paired decode change +5.00%", confirm(pairs))
        self.assertIn("power_cap", compare(pairs[0]))
        for point in pairs[0][1]["gpu_trace"]:
            point["sm_mhz"] = "1900"
        self.assertIn("SM 1600 vs 1900 MHz", confirm(pairs))
        self.assertIn("Paired decode change +5.00%", confirm(pairs))
        pairs[0][1]["gpu_trace"].pop()
        with self.assertRaises(ValueError):
            confirm(pairs)
        del pairs[0][1]["gpu_trace"]
        with self.assertRaises(ValueError):
            confirm(pairs)

    def trial(self, key, value, preset, rate=21):
        pairs = self.pairs()
        for pair in pairs:
            for row in pair:
                info = row["launch"]
                info["pair"] += f"-{key}-{value}"
                info["profile"] = dict(cache=2496, threads=8, batch=4096, draft=2)
                if row["candidate"] == "bloodrunner":
                    info["profile"][key] = value
                    info["preset"] = preset
                    for sample in row["samples"]:
                        sample["decode_tps"] = rate
                row["gpu_trace"] = [
                    dict(sample=i, phase=phase, sm_mhz="1600", watts="85")
                    for i in (1, 2, 3) for phase in ("prefill", "decode")
                ]
        return pairs

    def test_expert_implementation_requires_matched_traced_replays(self):
        pairs = self.trial("draft", 3, "adaptive-mtp")
        for pair in pairs:
            for row in pair:
                direct = row["candidate"] == "patched"
                row["launch"]["profile"]["draft"] = 3
                row["launch"].update(replay=True, preset="adaptive-mtp", expert=dict(
                    mode="observe" if direct else "adaptive", library_sha256="b"*64,
                    layer_tokens=128, hits=192, uploads=4, bytes=6815744,
                    single=0 if direct else 32, split=64 if direct else 32))
        self.assertIn("32 single, 32 split", confirm(pairs))
        inactive = deepcopy(pairs)
        inactive[0][1]["launch"]["expert"]["single"] = 0
        self.assertIn("No single-pass execution", confirm(inactive))
        for key, value in (("mode", "adaptive"), ("single", 1), ("uploads", -1), ("bytes", 0),
                           ("library_sha256", "a"*64), ("library_sha256", None)):
            broken = deepcopy(pairs)
            broken[0][0]["launch"]["expert"][key] = value
            with self.assertRaises(ValueError):
                confirm(broken)
        for row in pairs[0]:
            row["launch"]["expert"]["library_sha256"] = "a"*64
        with self.assertRaisesRegex(ValueError, "Different workload"):
            confirm(pairs)

    def test_placement_isolated_at_fixed_capacity(self):
        pairs = self.trial("draft", 3, "adaptive-mtp")
        for pair in pairs:
            for row in pair:
                direct = row["candidate"] == "patched"
                row["launch"]["profile"]["draft"] = 3
                row["launch"].update(replay=True, preset="adaptive-mtp", expert=dict(
                    mode="observe" if direct else "placement", library_sha256="b"*64,
                    layer_tokens=128, hits=192, uploads=4, bytes=6815744, single=0, split=64,
                    layout=dict(layers=40, experts=256, resident=1535, borrowed=632, original=12,
                                moved=12 if direct else 6, target=0 if direct else 44)))
        self.assertIn("Borrowed layers 12 → 6", confirm(pairs))
        for key, value in (("moved", 2), ("moved", 12), ("borrowed", 633), ("moved", 4), ("target", 0), ("target", 43)):
            broken = deepcopy(pairs)
            broken[0][1]["launch"]["expert"]["layout"][key] = value
            with self.assertRaises(ValueError):
                confirm(broken)
        for key, value in (("layout", {}), ("single", 1), ("split", 63), ("layer_tokens", 64)):
            broken = deepcopy(pairs)
            broken[0][1]["launch"]["expert"][key] = value
            with self.assertRaises(ValueError):
                confirm(broken)

    def test_select_independent_winners_and_keep_defaults(self):
        draft = self.trial("draft", 3, "adaptive-mtp")
        better = self.trial("draft", 4, "adaptive-mtp", rate=22)
        threads = self.trial("threads", 12, "adaptive-threads")
        cache = self.trial("cache", 2752, "adaptive-cache", rate=20.4)
        control = self.trial("draft", 2, "reference", rate=23)
        self.assertIn("needs the opposite order", select_trials(draft[:1]))
        self.assertIn("-Draft 4 ", select_trials(draft + better + control))
        result = select_trials(draft + better + threads + cache + control)
        self.assertIn("-Preset combined -TrialCacheMiB 2752 -Draft 4 -Batch 4096 -Threads 12", result)
        better[1][0]["samples"][0]["decode_tps"] = 30
        self.assertIn("-Draft 4 ", select_trials(draft + better + threads))

    def test_provisional_and_mixed_results(self):
        a = self.trial("cache", 3008, "adaptive-cache", rate=20.1)
        self.assertIn("3008 · +0.50% (provisional)", select_trials(a[:1]))
        self.assertIn("-TrialCacheMiB 3008", select_trials(a[:1]))
        a[0][0]["launch"]["released"] = False
        with self.assertRaises(ValueError):
            select_trials(a[:1])
        a = self.trial("threads", 12, "adaptive-threads", rate=22)
        for sample in a[1][0]["samples"]:
            sample["decode_tps"] = 18
        result = select_trials(a)
        self.assertIn("Direction changed", result)
        self.assertIn("-0.50%", result)
        self.assertNotIn("-Preset combined", result)

    def test_selection_rejects_mixed_evidence(self):
        trial = self.trial("draft", 3, "adaptive-mtp")
        with self.assertRaises(ValueError):
            select_trials(trial + trial)
        for key, value in (("engine_sha256", "other"), ("revision", "other"), ("seed", 42)):
            other = self.trial("batch", 1024, "adaptive-batch")
            for pair in other:
                for row in pair:
                    row[key] = value
            with self.assertRaises(ValueError):
                select_trials(trial + other)
        trial[0][1]["launch"]["profile"]["threads"] = 4
        with self.assertRaises(ValueError):
            select_trials(trial)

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
