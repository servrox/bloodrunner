"""Compare three local measurement reports without publishing prompts or paths."""
import argparse
import json
from pathlib import Path


def compare(rows):
    by_name = {r["candidate"].lower(): r for r in rows}
    order = ("stock", "patched", "bloodrunner")
    if len(rows) != 3 or set(by_name) != set(order):
        raise ValueError("Provide one run per candidate")
    for key in ("context", "prompt_tokens", "input_sha256", "output_tokens", "seed"):
        if len({r[key] for r in rows}) != 1:
            raise ValueError(f"Different {key}")
    if by_name["patched"]["engine_sha256"] != by_name["bloodrunner"]["engine_sha256"]:
        raise ValueError("Patched engine differs")
    for key in ("gpu", "driver"):
        if len({s[key] for r in rows for s in r["snapshots"]}) != 1:
            raise ValueError(f"Different {key}")
    if any(len(r["samples"]) != 3 for r in rows) or len({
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
    for name in order:
        summary = by_name[name]["summary"]
        values = [summary[k] for k in ("ttft_ms", "total_ms", "prefill_tps", "decode_tps", "mtp_percent")]
        lines.append("| " + name + " | " + " | ".join("—" if v is None else f"{v:.2f}" for v in values) + " |")
    return "\n".join(lines)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("reports", type=Path, nargs=3)
    print(compare([json.loads(path.read_text(encoding="utf-8-sig")) for path in parser.parse_args().reports]))
