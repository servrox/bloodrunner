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
    lines.extend(["", "One pair is exploratory. Repeat in reverse order before drawing conclusions."])
    return "\n".join(lines)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("reports", type=Path, nargs="+")
    print(compare([json.loads(path.read_text(encoding="utf-8-sig")) for path in parser.parse_args().reports]))
