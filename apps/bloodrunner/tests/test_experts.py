import hashlib
import itertools
import json
import os
from pathlib import Path
import struct
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from compare import load_report
from expert_compare import analyze
from expert_replay import CASES, MODES, belady, frequencies, replay, routes, simulate, tuner


def synthetic():
    blob = bytearray(struct.pack("<4s6I40I2d3QIQ", b"MCT1", 41, 8, 1, 0, 256, 40,
                                 *range(40), 1, 1, 10240, 10240, 256, 1, 1))
    ends = [len(blob)]
    for i in range(19):
        for layer in range(40):
            blob.extend(struct.pack("<3i8i", layer, 8, 8, *range(i, i + 8)))
        ends.append(len(blob))
    return blob, ends


class Profiles(unittest.TestCase):
    def test_parser(self):
        blob, ends = synthetic()
        size, rows = routes(blob, ends)
        self.assertEqual((size, len(rows), len(rows[-1])), (1, 20, 40))
        for bad, offsets in [(blob[:-1], ends), (b"XXXX" + blob[4:], ends),
                             (blob, ends[:-1]), (blob, [ends[0]+1]+ends[1:]),
                             (blob[:-4] + struct.pack("<i", 256), ends)]:
            with self.assertRaises(ValueError):
                routes(bad, offsets)

    def test_frequencies_weight_each_task_equally(self):
        scores = frequencies([[(0, [0])], [(1, [1]*17)]])
        self.assertEqual(scores[0], scores[257])

    def test_belady_with_resets_and_simultaneous_experts(self):
        # Optimal initial content is free in the persistent group only.
        events = [[(0, [1, 2]), (0, [2, 3]), (0, [1, 3]), (1, [4])], [(1, [4])]]
        self.assertEqual(belady(events, 1, 2, 2), [3, 1])
        for stream in itertools.product(range(3), repeat=5):
            best = {frozenset(): 0}
            for e in stream:
                nxt = {}
                for state, misses in best.items():
                    union = state | {e}
                    possible = [union] if len(union) <= 2 else [union - {k} for k in state]
                    for new in possible:
                        nxt[new] = min(nxt.get(new, 10), misses + (e not in state))
                best = nxt
            self.assertEqual(belady([[(1, [e]) for e in stream]], 1, 2, 2), [min(best.values())])

    def test_bad_upstream_code_is_not_loaded(self):
        with self.assertRaises(ValueError):
            tuner(Path(__file__))

    @unittest.skipUnless(os.getenv("BR_TUNER") and os.getenv("BR_LIBRARY"), "needs the pinned offline simulator and library")
    def test_full_replay(self):
        upstream, lib = Path(os.environ["BR_TUNER"]), Path(os.environ["BR_LIBRARY"])
        event = [(layer, list(range(8))) for layer in range(40)]
        rows = simulate(tuner(upstream), [event]*2, 28, 1535, 632)
        self.assertEqual([r["borrowed"] for r in rows], [96, 96])
        self.assertEqual(rows[1]["resident"], 0)
        data, offsets = synthetic()
        meta = dict(trace_sha256=hashlib.sha256(data).hexdigest(),
                    identity=dict(library=hashlib.sha256(lib.read_bytes()).hexdigest()),
                    startup=offsets[0], split=28, resident=1535, borrowed=632,
                    requests=[dict(case=c, input_sha256=f"{i:064x}", end=offsets[i+1])
                              for i, c in enumerate(["control"]*3 + CASES)])
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            (root/"trace.json").write_text(json.dumps(meta))
            (root/"routing.mct").write_bytes(data)
            result = replay(root, upstream, lib)
            self.assertEqual(set(result["policies"]), {"reference", *MODES})
            self.assertLessEqual(result["belady_minimum"], min(r["uploads"] for r in result["policies"].values()))
            self.assertEqual(len(json.loads((root/"profile.json").read_text())["scores"]), 10240)
            meta["requests"][-1]["case"] = "code-9"
            (root/"trace.json").write_text(json.dumps(meta))
            with self.assertRaisesRegex(ValueError, "Calibration"):
                replay(root, upstream, lib)

    def test_exclude_interrupted_pair(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            p = root/"last"/"pair.json"
            p.parent.mkdir()
            p.write_text("[]")
            (root/"study.status").write_text("Start last\nWSL started during pair, exclude from ranking")
            with self.assertRaisesRegex(ValueError, "WSL"):
                load_report(p)

    def pair(self, index):
        pair = []
        for direct in (True, False):
            samples = [dict(case=f"{kind}-{i}", input_sha256=f"{2*i+k:064x}", output_sha256="b"*64,
                            total_ms=1000, ttft_ms=500, prefill_tps=100,
                            decode_tps=100 if direct or k else 121)
                       for i in range(9, 13) for k, kind in enumerate(("chat", "code"))]
            pair.append(dict(candidate="patched" if direct else "bloodrunner",
                context=32768, prompt_tokens=2048, output_tokens=128, seed=77, revision="a"*40, engine_sha256="e"*64,
                samples=samples, identity=dict(library="a"*64, engine="e"*64),
                snapshots=[dict(gpu="fixture", driver="1", vram_mib=100, working_set_mib=200)]*10,
                gpu_trace=[dict(phase=p, sample=i, sm_mhz=2000) for p in ("decode", "prefill") for i in range(1,9)],
                launch=dict(pair=str(index), order="bloodrunner,patched" if index%2 else "patched,bloodrunner",
                            profile=dict(cache=2496, batch=4096, draft=3, threads=8), released=True, exit_code=0,
                            policy="hybrid-25", profile_sha256="f"*64),
                expert=dict(library_sha256="a"*64, mode="observe" if direct else "profile",
                            preferred=383, geometry=dict(resident=1535, borrowed=632, split=28),
                            single=0, split=1000, layer_tokens=100, hits=400, uploads=200, bytes=10000)))
        return pair[::-1] if index%2 else pair

    def test_orders_parity_and_equal_task_weights(self):
        pairs = [self.pair(i) for i in range(6)]
        self.assertFalse(analyze(pairs[:-1])["complete"])
        result = analyze(pairs)
        self.assertTrue(result["consistent_decode_gain"])
        self.assertAlmostEqual(result["changes_percent"]["ratios"]["decode_tps"], 10)
        with self.assertRaisesRegex(ValueError, "Repeated start"):
            analyze(pairs*2)
        pairs[-1][0]["samples"][0]["output_sha256"] = "d"*64
        with self.assertRaisesRegex(ValueError, "Token drift"):
            analyze(pairs)


if __name__ == "__main__":
    unittest.main()
