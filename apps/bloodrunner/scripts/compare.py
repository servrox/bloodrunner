"""Compare patched and supervised (optionally stock) measurement reports without publishing prompts or paths."""
import argparse
import json
import math
from statistics import geometric_mean, median
from pathlib import Path


METRICS = ("ttft_ms", "total_ms", "prefill_tps", "decode_tps")


def summarize(samples):
    result = {}
    for key in METRICS:
        values = [sample.get(key) for sample in samples]
        if any(type(x) not in (int, float) or not math.isfinite(x) or x <= 0 for x in values):
            raise ValueError(f"Invalid {key}")
        result[key] = median(values)
    if any(s["total_ms"] < s["ttft_ms"] for s in samples):
        raise ValueError("TTFT exceeds total time")
    counts = [(s.get("drafted"), s.get("accepted")) for s in samples]
    if all(pair == (None, None) for pair in counts):
        return result | {"mtp_percent": None}
    if any(type(d) is not int or type(a) is not int or not 0 <= a <= d for d, a in counts):
        raise ValueError("Invalid draft counts")
    total = sum(d for d, _ in counts)
    return result | {"mtp_percent": 100 * sum(a for _, a in counts) / total if total else None}


def gpu_summary(row, phase, sample_count=3):
    points = [p for p in row["gpu_trace"] if p["phase"] == phase]
    if {p["sample"] for p in points} != set(range(1, sample_count + 1)):
        raise ValueError(f"Incomplete {phase} trace")

    def readings(key):
        values = [float(p[key]) for p in points if p.get(key) not in (None, "N/A", "[N/A]")]
        if len(values) != len(points) or not all(map(math.isfinite, values)):
            return None
        return values

    clocks = readings("sm_mhz")
    if not clocks or min(clocks) <= 0:
        raise ValueError("Invalid clock data")
    watts = readings("watts")
    return {
        "sm": median(clocks), "watts": median(watts) if watts else None,
        "events": sorted(k for k in ("power_cap", "sw_thermal", "hw_slowdown", "power_brake")
                         if any(p.get(k) == "Active" for p in points)),
    }


def gpu_lines(rows):
    if not any("gpu_trace" in r for r in rows):
        return []
    if not all("gpu_trace" in r for r in rows):
        raise ValueError("Cannot mix traced and untraced runs")
    lines = ["", "| Candidate | Phase | Median SM MHz | Median W | Limit flags observed |",
             "|---|---|---:|---:|---|"]
    for row in rows:
        for phase in ("prefill", "decode"):
            metrics = gpu_summary(row, phase)
            watts = "—" if metrics["watts"] is None else f"{metrics['watts']:.1f}"
            flags = ", ".join(metrics["events"]) or "—"
            lines.append(f"| {row['candidate']} | {phase} | {metrics['sm']:.0f} | {watts} | {flags} |")
    return lines


def compare(rows):
    by_name = {r["candidate"].lower(): r for r in rows}
    order = (("stock",) if "stock" in by_name else ()) + ("patched", "bloodrunner")
    if len(rows) != len(order) or set(by_name) != set(order):
        raise ValueError("Provide one run per candidate")
    for row in rows:
        if len(row["samples"]) != 3 or len(row["snapshots"]) != 5:
            raise ValueError("Incomplete measurement")
        if not row.get("engine_sha256") or not row.get("input_sha256") or any(
            not sample.get("output_sha256") for sample in row["samples"]
        ):
            raise ValueError("Missing digest")
    for key in ("context", "prompt_tokens", "input_sha256", "output_tokens", "seed"):
        if len({r[key] for r in rows}) != 1:
            raise ValueError(f"Different {key}")
    if by_name["patched"]["engine_sha256"] != by_name["bloodrunner"]["engine_sha256"]:
        raise ValueError("Patched engine differs")
    for key in ("gpu", "driver"):
        if len({s[key] for r in rows for s in r["snapshots"]}) != 1:
            raise ValueError(f"Different {key}")
    if len({
        s["output_sha256"] for r in rows for s in r["samples"]
    }) != 1:
        raise ValueError("Missing samples or output drift")
    first = rows[0]
    lines = [
        f"## {first['prompt_tokens']} input tokens / {first['context']} capacity",
        "",
        "Medians of three runs after warmup. Verify launch settings and shard hashes separately.",
        "",
        "| Candidate | TTFT ms | Total ms | Prefill tok/s | Decode tok/s | MTP accepted % |",
        "|---|---:|---:|---:|---:|---:|",
    ]
    summaries = {name: summarize(by_name[name]["samples"]) for name in order}
    for name in order:
        summary = summaries[name]
        values = [summary[k] for k in ("ttft_ms", "total_ms", "prefill_tps", "decode_tps", "mtp_percent")]
        lines.append("| " + name + " | " + " | ".join("—" if v is None else f"{v:.2f}" for v in values) + " |")
    baseline = summaries["patched"]
    candidate = summaries["bloodrunner"]
    lines.extend(["", "Bloodrunner relative to patched (positive means faster)", ""])
    for key in METRICS:
        delta = 100 * (candidate[key] - baseline[key]) / baseline[key]
        if key.endswith("_ms"):
            delta = -delta
        lines.append(f"- {key} {delta:+.2f}%")
    lines.extend(gpu_lines(rows))
    lines.extend(expert_lines(rows))
    lines.extend(["", "One pair is exploratory. Repeat in reverse order before drawing conclusions."])
    return "\n".join(lines)


def placement_lines(rows):
    by_name = {r["candidate"]: r["launch"]["expert"] for r in rows}
    a, b = by_name["patched"], by_name["bloodrunner"]
    if "layout" not in a and "layout" not in b and b.get("mode") != "placement":
        return []
    if b["mode"] != "placement" or b["single"] or a["split"] != b["split"] or a["layer_tokens"] != b["layer_tokens"]:
        raise ValueError("Placement needs matching split calls and token coverage")
    for item in (a, b):
        layout = item.get("layout", {})
        for key in ("layers", "experts", "resident", "borrowed", "original", "moved", "target"):
            n = layout.get(key)
            if type(n) is not int or n < (0 if key == "target" else 1):
                raise ValueError("Missing or invalid layout")
        if (layout["resident"] > (layout["layers"] - layout["moved"]) * layout["experts"]
                or layout["borrowed"] > layout["moved"] * layout["experts"]):
            raise ValueError("Placement lost capacity")
    left, right = a["layout"], b["layout"]
    if any(left[k] != right[k] for k in ("layers", "experts", "resident", "borrowed", "original")):
        raise ValueError("Different cache capacity or base split")
    if (left["target"] or left["moved"] != left["original"] or not 1 <= right["target"] <= right["experts"]
            or right["moved"] >= left["moved"]):
        raise ValueError("Inactive or unexpected placement")
    expected = max(1 + (right["borrowed"] - 1) // right["experts"],
                   right["layers"] - right["resident"] // right["target"])
    if right["moved"] != expected:
        raise ValueError("Placement disagrees with requested target")
    return [f"- Borrowed layers {left['moved']} → {right['moved']} with {left['resident']} persistent and "
            f"{left['borrowed']} borrowed slots. Target {right['target']} slots per persistent layer."]


def expert_lines(rows):
    if not any("expert" in row.get("launch", {}) for row in rows):
        return []
    if len(rows) != 2 or not all(row.get("gpu_trace") and row["launch"].get("replay") for row in rows):
        raise ValueError("Expert experiment requires a traced replay")
    if rows[0]["launch"]["profile"] != rows[1]["launch"]["profile"]:
        raise ValueError("Expert profiles differ")
    lines = ["", "Expert counters at completed cache downloads (including warmup, excluding unreported tail)"]
    hashes = set()
    for row in rows:
        expert = row["launch"].get("expert", {})
        direct = row["candidate"] == "patched"
        if expert.get("mode") not in (("observe",) if direct else ("adaptive", "placement")):
            raise ValueError("Missing or incorrect expert mode")
        digest = expert.get("library_sha256")
        if not isinstance(digest, str) or len(digest) != 64 or any(c not in "0123456789abcdefABCDEF" for c in digest):
            raise ValueError("Invalid expert library digest")
        hashes.add(digest)
        for key in ("single", "split", "hits", "uploads", "bytes", "layer_tokens"):
            if type(expert.get(key)) is not int or expert[key] < 0:
                raise ValueError("Invalid expert counters")
        if (not expert["layer_tokens"] or not expert["hits"] + expert["uploads"]
                or not expert["single"] + expert["split"] or (direct and expert["single"])
                or bool(expert["uploads"]) != bool(expert["bytes"])):
            raise ValueError("Inconsistent expert counters")
        lines.append(f"- {expert['mode']}: {expert['single']} single, {expert['split']} split layer calls, "
                     f"{expert['hits']} hits, {expert['uploads']} uploads ({expert['bytes'] / 2**20:.2f} MiB)")
        if expert["mode"] == "adaptive" and not expert["single"]:
            lines.append("- No single-pass execution observed. Cannot attribute a gain to scheduling.")
    if len(hashes) != 1:
        raise ValueError("Different expert libraries")
    return lines + placement_lines(rows)


def identity(row):
    info = row["launch"]
    return (row["revision"], row["engine_sha256"], row["context"], row["prompt_tokens"],
            row["input_sha256"], row["output_tokens"], row["samples"][0]["output_sha256"],
            row["seed"], row["snapshots"][0]["gpu"], row["snapshots"][0]["driver"],
            tuple(info["shards"]), info["vocab_sha256"], info["kernels"], info["supervisor_sha256"],
            info.get("expert", {}).get("library_sha256"))


def check_pairs(pairs):
    """Validate measurements, then rank by equal-weight relative decode speed."""
    if len(pairs) not in (1, 2):
        raise ValueError("Expected one pair or two opposite launch orders")
    if len({bool(row.get("gpu_trace")) for pair in pairs for row in pair}) != 1:
        raise ValueError("Trace settings differ across orders")
    identities = set()
    seen = set()
    lines = []
    ratios = []
    for pair in pairs:
        compare(pair)
        if len(pair) != 2:
            raise ValueError("Expected direct and supervised reports only")
        rows = {r["candidate"]: r for r in pair}
        a, b = rows["patched"], rows["bloodrunner"]
        order = ",".join(r["candidate"] for r in pair)
        pair_id = a["launch"]["pair"]
        if not pair_id or pair_id in seen:
            raise ValueError("Duplicate run")
        seen.add(pair_id)
        for row in pair:
            info = row["launch"]
            if (info["pair"] != pair_id or info["order"] != order or not info["released"]
                    or (row is b and info["exit_code"] != 0)):
                raise ValueError("Invalid run or shutdown evidence")
            if info["profile"]["cache"] < 256:
                raise ValueError("Invalid cache")
            identities.add(identity(row))
        if a["launch"]["replay"] != b["launch"]["replay"]:
            raise ValueError("Replay mismatch")
        if a["launch"]["replay"] and a["launch"]["profile"] != b["launch"]["profile"]:
            raise ValueError("Replay settings differ")
        direct, supervised = (summarize(r["samples"]) for r in (a, b))
        ratio = supervised["decode_tps"] / direct["decode_tps"]
        ratios.append(ratio)
        ttft = supervised["ttft_ms"] / direct["ttft_ms"]
        total = supervised["total_ms"] / direct["total_ms"]
        spreads = []
        for row in pair:
            rates = [s["decode_tps"] for s in row["samples"]]
            spreads.append(100 * (max(rates) - min(rates)) / median(rates))
        line = (f"- {order} decode {ratio - 1:+.2%}, maximum sample spread {max(spreads):.2f}%, "
                f"TTFT {ttft - 1:+.2%}, total time {total - 1:+.2%}")
        if a.get("gpu_trace"):
            direct_sm, trial_sm = (gpu_summary(row, "decode")["sm"] for row in (a, b))
            line += f", SM {direct_sm:g} vs {trial_sm:g} MHz"
        if abs(ratio - 1) * 100 <= max(spreads):
            line += " (within sample spread)"
        lines.append(line)
        lines.extend(expert_lines(pair))
    if len(identities) != 1:
        raise ValueError("Different workload, output, build or hardware")
    if len(pairs) == 1:
        lines.append("- Provisional, needs the opposite order.")
    else:
        if pairs[0][0]["candidate"] == pairs[1][0]["candidate"]:
            raise ValueError("Reverse the launch order")
        for left, right in zip(pairs[0], reversed(pairs[1])):
            for field in ("mode", "layout"):
                if left["launch"].get("expert", {}).get(field) != right["launch"].get("expert", {}).get(field):
                    raise ValueError(f"Different expert {field} across repetitions")
            for field in ("profile", "preset", "replay"):
                if left["launch"][field] != right["launch"][field]:
                    raise ValueError(f"Different {field} across repetitions")
            x, y = (summarize(r["samples"])["decode_tps"] for r in (left, right))
            lines.append(f"- {left['candidate']} decode spread between starts {max(x, y)/min(x, y) - 1:.2%}")
        if min(ratios) < 1 < max(ratios):
            lines.append("- Direction changed with launch order.")
    score = geometric_mean(ratios)
    return score, "\n".join(lines)


def confirm(pairs):
    if len(pairs) != 2:
        raise ValueError("Need one forward and one reverse pair")
    score, report = check_pairs(pairs)
    return f"## Paired decode change {score - 1:+.2%}\n\n{report}"


REFERENCE = {"draft": 2, "cache": 2496, "batch": 4096, "threads": 8}
TRIALS = {
    "draft": ("adaptive-mtp", (1, 3, 4)),
    "cache": ("adaptive-cache", (2752, 2880, 3008)),
    "batch": ("adaptive-batch", (1024, 2048)),
    "threads": ("adaptive-threads", (4, 12)),
}


def select_trials(pairs):
    """Rank isolated trials from the same short workload for follow-up testing."""
    groups = {}
    seen = set()
    identities = set()
    for pair in pairs:
        compare(pair)
        if len(pair) != 2:
            raise ValueError("Expected direct and supervised reports only")
        rows = {r["candidate"]: r for r in pair}
        direct, trial = rows["patched"], rows["bloodrunner"]
        a, b = direct["launch"], trial["launch"]
        if a["pair"] in seen or not a["pair"] or a["pair"] != b["pair"]:
            raise ValueError("Duplicate or mismatched pair")
        seen.add(a["pair"])
        if (a["replay"] or b["replay"] or a["preset"] != "reference"
                or a["profile"] != REFERENCE or not direct.get("gpu_trace")):
            raise ValueError("Expected a traced, isolated experiment against reference")
        if (direct["context"], direct["prompt_tokens"], direct["output_tokens"], direct["seed"]) != (32768, 2048, 128, 77):
            raise ValueError("Wrong selection workload")
        identities.update(identity(row) for row in pair)
        if b["preset"] == "reference" and b["profile"] == REFERENCE:
            continue  # The identical-settings control cannot win a tuning trial.
        changed = [key for key in REFERENCE if b["profile"].get(key) != REFERENCE[key]]
        if len(changed) != 1 or b["profile"].keys() != REFERENCE.keys():
            raise ValueError("Expected precisely one changed setting")
        key = changed[0]
        value = b["profile"][key]
        preset, allowed = TRIALS[key]
        if b["preset"] != preset or type(value) is not int or value not in allowed:
            raise ValueError("Unexpected trial profile")
        groups.setdefault((key, value), []).append(pair)
    if len(identities) != 1:
        raise ValueError("Different workload, output, build or hardware across trials")

    config = REFERENCE.copy()
    lines = ["## Tuning candidates", "", "Higher decode is better. Positive latency changes mean slower responses."]
    for key in REFERENCE:
        ranked = []
        for (setting, value), group in groups.items():
            if setting == key:
                score, report = check_pairs(group)
                ranked.append((score, len(group), value, report))
        if not ranked:
            continue
        ranked.sort(key=lambda item: (-item[0], -item[1], item[2]))
        best, _, value, _ = ranked[0]
        if best > 1:
            config[key] = value
        for score, count, value, report in ranked:
            note = " (provisional)" if count == 1 else ""
            lines.extend(["", f"### {key} {value} · {score - 1:+.2%}{note}", report])
    if config == REFERENCE:
        lines.extend(["", "Reference has the highest observed decode speed."])
    else:
        lines.extend(["", "Next experiment only. Measure in both orders, then repeat with -Replay.",
                      "", "-Preset combined -TrialCacheMiB {cache} -Draft {draft} -Batch {batch} -Threads {threads}".format(**config)])
    return "\n".join(lines)


def load_report(path):
    if (path.parent / "invalid").exists():
        raise ValueError(f"Excluded interrupted measurement: {path.parent.name}")
    status = path.parent.parent / "study.status"
    if path.name == "pair.json" and status.is_file():
        log = status.read_text(encoding="utf-8-sig")
        # A previous Windows launcher wrote pair.json before checking WSL.
        if ("WSL started during pair" in log and f"Start {path.parent.name}" in log
                and f"{path.parent.name} clean and token parity matched" not in log):
            raise ValueError(f"WSL interrupted {path.parent.name}")
    return json.loads(path.read_text(encoding="utf-8-sig"))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("reports", type=Path, nargs="+")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--select", action="store_true", help="screen traced sweep pair.json files for a combined trial")
    mode.add_argument("--confirm", action="store_true", help="check two opposite-order pair.json files")
    args = parser.parse_args()
    reports = [load_report(path) for path in args.reports]
    action = select_trials if args.select else confirm if args.confirm else compare
    print(action(reports))
