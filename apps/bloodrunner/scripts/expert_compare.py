"""Validate held-out matched pairs. Weight tasks, starts and launch orders equally."""
import argparse
import json
from pathlib import Path
import re
from statistics import geometric_mean, median
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from compare import METRICS, gpu_summary, load_report, summarize
from expert_replay import MODES


def digest(s):
    if not isinstance(s, str) or not re.fullmatch("[0-9A-Fa-f]{64}", s):
        raise ValueError("Invalid artifact or token digest")
    return s


def analyze(pairs):
    starts = set()
    signatures = set()
    outputs = {}
    orders = {"patched": [], "bloodrunner": []}
    for pair in pairs:
        if sorted(r["candidate"] for r in pair) != ["bloodrunner", "patched"]:
            raise ValueError("Expected one direct and one supervised arm")
        order = ",".join(r["candidate"] for r in pair)
        ident = pair[0]["launch"]["pair"]
        if not ident or ident in starts:
            raise ValueError("Repeated start")
        starts.add(ident)
        rates, clocks, transfers = {}, {}, {}
        for r in pair:
            name, info, identity = r["candidate"], r["launch"], r["identity"]
            stats = r["expert"]
            depth = r["prompt_tokens"]
            if ((depth, r["context"]) not in ((2048, 32768), (32000, 32768), (64000, 262144))
                    or r["seed"] != 77 or r["output_tokens"] != 128):
                raise ValueError("Unexpected workload")
            if info["profile"] != dict(cache=2496, batch=4096, draft=3, threads=8):
                raise ValueError("Changed benchmark settings")
            if (info["order"] != order or info["pair"] != ident or not info["released"]
                    or (name == "bloodrunner" and info["exit_code"] != 0)):
                raise ValueError("Invalid order or shutdown")
            if info["policy"] not in MODES or stats["mode"] != ("profile" if name == "bloodrunner" else "observe"):
                raise ValueError("Missing or inactive candidate")
            if stats["single"] or stats["split"] <= 0 or stats["layer_tokens"] <= 0:
                raise ValueError("Incorrect schedule")
            if digest(identity["library"]) != stats["library_sha256"] or digest(identity["engine"]) != r["engine_sha256"]:
                raise ValueError("Artifact mismatch")
            if name == "bloodrunner":
                share = MODES[info["policy"]] or 100
                if stats["preferred"] != stats["geometry"]["resident"] * share // 100:
                    raise ValueError("Wrong number of preferred experts")
            count = 4 if depth == 2048 else 2
            cases = [f"{c}-{i}" for i in range(9, 9 + count) for c in ("chat", "code")]
            if [s["case"] for s in r["samples"]] != cases or len(r["snapshots"]) != len(cases) + 2:
                raise ValueError("Incomplete held-out suite")
            if len({s["input_sha256"] for s in r["samples"]}) != len(cases):
                raise ValueError("Repeated held-out input")
            for sample in r["samples"]:
                key = (digest(sample["input_sha256"]), digest(sample["output_sha256"]))
                if outputs.setdefault(sample["case"], key) != key:
                    raise ValueError("Token drift across arms or starts")
            for gauge in r["snapshots"]:
                signatures.add((depth, r["context"], r["revision"], gauge["gpu"], gauge["driver"],
                                json.dumps(identity, sort_keys=True), json.dumps(stats["geometry"], sort_keys=True),
                                digest(info["profile_sha256"]), info["policy"]))
            summarize(r["samples"])
            rates[name] = r["samples"]
            clocks[name] = {p: gpu_summary(r, p, len(cases)) for p in ("decode", "prefill")}
            transfers[name] = {k: stats[k] for k in ("hits", "uploads", "bytes", "layer_tokens", "split")}
        if len(signatures) != 1:
            raise ValueError("Workload, profile, hardware or build changed")
        direct, trial = rates["patched"], rates["bloodrunner"]
        def ratios(a, b):
            return {k: geometric_mean(y[k] / x[k] for x, y in zip(a, b)) for k in METRICS}
        orders[pair[0]["candidate"]].append(dict(
            pair=ident, clocks=clocks, transfers=transfers, ratios=ratios(direct, trial),
            chat=ratios(direct[::2], trial[::2]), code=ratios(direct[1::2], trial[1::2]),
            medians={arm: summarize(samples) for arm, samples in rates.items()},
            peak_sampled_vram={row["candidate"]: max(int(s["vram_mib"]) for s in row["snapshots"]) for row in pair},
            peak_sampled_ram={row["candidate"]: max(float(s["working_set_mib"]) for s in row["snapshots"]) for row in pair}))
    if not starts:
        raise ValueError("No complete pairs")
    def score(metric, group):
        return geometric_mean(geometric_mean(row[group][metric] for row in rows) for rows in orders.values() if rows)
    needed = 3 if depth == 2048 else 1
    complete = all(len(rows) >= needed for rows in orders.values())
    gains = [r["ratios"]["decode_tps"] for rows in orders.values() for r in rows]
    return dict(depth=depth, policy=info["policy"], complete=complete, measured_responses=len(starts)*len(cases)*2,
                consistent_decode_gain=complete and min(gains) > 1, orders=orders,
                changes_percent={g: {k: 100*(score(k, g) - 1) for k in METRICS} for g in ("ratios", "chat", "code")},
                median_decode_change_percent=100*(median(gains)-1))


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("pairs", type=Path, nargs="+")
    args = cli.parse_args()
    print(json.dumps(analyze([load_report(p) for p in args.pairs]), indent=2))
