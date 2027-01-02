"""Compare patched and supervised (optionally stock) measurement reports without publishing prompts or paths."""
import argparse
import json
import math
from statistics import median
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


def gpu_summary(row, phase):
    points = [p for p in row["gpu_trace"] if p["phase"] == phase]
    if {p["sample"] for p in points} != {1, 2, 3}:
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
    lines.extend(["", "One pair is exploratory. Repeat in reverse order before drawing conclusions."])
    return "\n".join(lines)


def identity(row):
    info = row["launch"]
    return (row["revision"], row["engine_sha256"], row["context"], row["prompt_tokens"],
            row["input_sha256"], row["output_tokens"], row["samples"][0]["output_sha256"],
            row["seed"], row["snapshots"][0]["gpu"], row["snapshots"][0]["driver"],
            tuple(info["shards"]), info["vocab_sha256"], info["kernels"], info["supervisor_sha256"])


def check_pairs(pairs):
    """Check independent launch order, identity and per-pair improvement gates."""
    if len(pairs) != 2:
        raise ValueError("Need one forward and one reverse pair")
    if len({bool(row.get("gpu_trace")) for pair in pairs for row in pair}) != 1:
        raise ValueError("Trace settings differ across orders")
    identities = set()
    seen = set()
    lines = ["## Repeatability check", ""]
    passed = True
    gains = []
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
        gain = 100 * (supervised["decode_tps"] - direct["decode_tps"]) / direct["decode_tps"]
        gains.append(gain)
        spreads = []
        for row in pair:
            rates = [s["decode_tps"] for s in row["samples"]]
            spreads.append(100 * (max(rates) - min(rates)) / median(rates))
        latency_ok = all(supervised[k] <= direct[k] * 1.05 for k in ("ttft_ms", "total_ms"))
        if a.get("gpu_trace"):
            clocks = [gpu_summary(row, "decode")["sm"] for row in (a, b)]
            if max(clocks) / min(clocks) > 1.05:
                passed = False
                lines.append("- Decode clock mismatch over 5%, repeat under matched conditions")
        passed &= gain >= 5 and gain > max(spreads) and latency_ok
        lines.append(f"- {order} decode {gain:+.2f}%, maximum sample spread {max(spreads):.2f}%, "
                     f"latency guard {'passed' if latency_ok else 'failed'}")
    if len(identities) != 1:
        raise ValueError("Different workload, output, build or hardware")
    if pairs[0][0]["candidate"] == pairs[1][0]["candidate"]:
        raise ValueError("Reverse the launch order")
    for left, right in zip(pairs[0], reversed(pairs[1])):
        for field in ("profile", "preset", "replay"):
            if left["launch"][field] != right["launch"][field]:
                raise ValueError(f"Different {field} across repetitions")
        x, y = (summarize(r["samples"])["decode_tps"] for r in (left, right))
        if max(x, y) / min(x, y) > 1.05:
            passed = False
            lines.append(f"- {left['candidate']} varied by more than 5% between starts")
    lines.append("\n" + ("5% measurement gate passed" if passed else "Inconclusive or below target"))
    return passed, min(gains), "\n".join(lines)


def confirm(pairs):
    return check_pairs(pairs)[2]


REFERENCE = {"draft": 2, "cache": 2496, "batch": 4096, "threads": 8}
TRIALS = {
    "draft": ("adaptive-mtp", (1, 3, 4)),
    "cache": ("adaptive-cache", (2752, 2880, 3008)),
    "batch": ("adaptive-batch", (1024, 2048)),
    "threads": ("adaptive-threads", (4, 12)),
}


def select_trials(pairs):
    """Combine only repeatable, isolated improvements from the same short workload."""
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

    winners = {}
    lines = ["## Tuning candidates", ""]
    for (key, value), group in sorted(groups.items()):
        if len(group) == 1:
            lines.append(f"- {key} {value} needs the opposite order")
            continue
        passed, floor, report = check_pairs(group)
        lines.extend([f"### {key} {value}", "", report, ""])
        if passed and (key not in winners or floor > winners[key][0]):
            winners[key] = (floor, value)
    if len(winners) < 2:
        lines.append("Fewer than two settings passed. No combined trial yet.")
        return "\n".join(lines)
    config = REFERENCE | {key: value for key, (_, value) in winners.items()}
    lines.extend(["Proposed experiment only. Measure in both orders, then repeat with -Replay.",
                  "", "-Preset combined -TrialCacheMiB {cache} -Draft {draft} -Batch {batch} -Threads {threads}".format(**config)])
    return "\n".join(lines)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("reports", type=Path, nargs="+")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--select", action="store_true", help="screen traced sweep pair.json files for a combined trial")
    mode.add_argument("--confirm", action="store_true", help="check two opposite-order pair.json files")
    args = parser.parse_args()
    reports = [json.loads(path.read_text(encoding="utf-8-sig")) for path in args.reports]
    action = select_trials if args.select else confirm if args.confirm else compare
    print(action(reports))
