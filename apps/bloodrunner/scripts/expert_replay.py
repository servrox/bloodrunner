"""Private, offline MCT1 replay for the pinned 40-layer Qwen preset."""
import argparse
import ctypes
import hashlib
import heapq
import json
from pathlib import Path
import struct

# scripts/moe-cache-tune.py at 8326b562193de2755c46e908ac4809fec089aa58 (MIT).
TUNER_SHA = "1d98184cde9ab6f58ecb1b67b4ed89dd22c1d5f3d9a18bc86fc1db1ade4088d2"
MODES = {"frequency": 100, "layer-balanced": 0, "hybrid-25": 25, "hybrid-50": 50, "hybrid-75": 75}
LAYERS, WIDTH, USED = 40, 256, 8
CASES = [f"{kind}-{i}" for i in range(1, 9) for kind in ("chat", "code")]


def tuner(path):
    # Load only the exact, verified bytes. Never run the upstream server sweep.
    source = path.read_bytes().replace(b"\r\n", b"\n")
    if hashlib.sha256(source).hexdigest() != TUNER_SHA:
        raise ValueError("Unexpected upstream simulator")
    namespace = {"__name__": "pinned_moe_tuner"}
    exec(compile(source, "moe-cache-tune.py", "exec"), namespace)
    return namespace["ClassLRU"]


def routes(data, boundaries):
    """Split cached microbatches at the client-recorded end of each request."""
    pos = 0

    def take(fmt):
        nonlocal pos
        size = struct.calcsize("<" + fmt)
        if pos + size > len(data):
            raise ValueError("Truncated MCT1 trace")
        result = struct.unpack_from("<" + fmt, data, pos)
        pos += size
        return result

    magic, layers, used, groups = take("4s3I")
    if magic != b"MCT1" or layers not in (40, 41) or used != USED or groups != 1:
        raise ValueError("Unexpected MCT1 model or group count")
    if take("3I") != (0, WIDTH, LAYERS) or take("40I") != tuple(range(LAYERS)):
        raise ValueError("Unexpected MCT1 expert layout")
    _, _, total, _, _, tensors = take("2d3QI")
    if not 1 <= tensors <= 4:
        raise ValueError("Unexpected expert tensors")
    size = sum(take(f"{tensors}Q"))
    if not size or size * WIDTH * LAYERS != total:
        raise ValueError("Invalid expert bytes")
    batches = []
    for end in boundaries:
        if type(end) is not int or not pos <= end <= len(data):
            raise ValueError("Invalid request boundary")
        events = []
        while pos < end:
            layer, used, n = take("3i")
            if not (0 <= layer < LAYERS and used == USED and 0 < n <= 32 * USED and n % USED == 0):
                raise ValueError("Invalid routing record")
            ids = take(f"{n}i")
            if min(ids) < 0 or max(ids) >= WIDTH:
                raise ValueError("Invalid expert ID")
            events.append((layer, ids))
        if pos != end or (batches and {il for il, _ in events} != set(range(LAYERS))):
            raise ValueError("Incomplete request")
        batches.append(events)
    if pos != len(data):
        raise ValueError("Unassigned trailing trace bytes")
    return size, batches


def rank(library, scores, slots, policy):
    """Use exactly the same Blood implementation for replay and native warmup."""
    cell = ctypes.c_int32
    fn = library.br_hot_plan
    fn.argtypes = [ctypes.POINTER(cell), ctypes.c_size_t, ctypes.c_uint64, ctypes.c_uint64,
                   cell, ctypes.POINTER(cell), ctypes.c_size_t]
    fn.restype = cell
    n = len(scores)
    array = cell * n
    result = array()
    count = fn(array(*scores), n, WIDTH, slots, MODES[policy], result, n)
    if library.blood_last_trap_code() or count < 1 or list(result).count(2) != count or sum(map(bool, result)) != slots:
        raise ValueError("Invalid Blood ranking")
    return list(result)


def frequencies(requests):
    # Normalize each task to equal weight regardless of draft acceptance.
    scores = [0] * (LAYERS * WIDTH)
    for events in requests:
        counts = [0] * len(scores)
        for il, ids in events:
            for e in ids:
                counts[il * WIDTH + e] += 1
        total = sum(counts)
        for i, count in enumerate(counts):
            scores[i] += (count * 10_000_000 + total // 2) // total
    return scores


def simulate(cache_type, requests, split, resident, borrowed, plan=None):
    """Return one row per cache epoch. The first is the server startup."""
    persistent = cache_type(range(split), WIDTH, resident)
    if plan is None:
        plan = [1] * resident
    for slot, key in enumerate(i for i, priority in enumerate(plan) if priority):
        il, e = divmod(key, WIDTH)
        persistent.use(il, key)
        if plan[key] == 2:
            persistent.crf[key] = 4.0
        persistent.key_of[slot] = key
        persistent.slot_map[il][e] = slot
        persistent.move(slot, persistent.class_of(key))
        persistent.n_filled += 1
    results = []
    temp = None
    for events in requests:
        # Large prefill invalidates borrowed slots, preserving usage history.
        fresh = cache_type(range(split, LAYERS), WIDTH, borrowed)
        if temp is not None:
            fresh.clock, fresh.crf, fresh.last_use = temp.clock, temp.crf, temp.last_use
        temp = fresh
        row = dict(resident=0, borrowed=0, uploads=0, lookups=0, evictions=0)
        for il, ids in events:
            bank = persistent if il < split else temp
            before = bank.n_filled
            uploads, _ = bank.plan(il, ids, USED, 0, lambda n: 0)
            row["resident" if il < split else "borrowed"] += uploads
            row["uploads"] += uploads
            row["evictions"] += uploads - (bank.n_filled - before)
            row["lookups"] += len(set(ids))
        results.append(row)
        for slot, key in enumerate(persistent.key_of):
            if 0 <= key < len(plan) and plan[key] == 2 and persistent.crf[key] < 4:
                persistent.crf[key] = 4.0
                persistent.move(slot, persistent.class_of(key))
    return results


def belady(requests, split, resident, borrowed):
    """Optimistic lower bound. Free optimal persistent warmup, empty temporary bank per prompt."""
    batches = [(i, il, {il * WIDTH + e for e in ids})
               for i, events in enumerate(requests) for il, ids in events]
    future = {}
    next_use = []
    for step in reversed(range(len(batches))):
        keys = batches[step][2]
        next_use.append({k: future.get(k, len(batches)) for k in keys})
        future.update(dict.fromkeys(keys, step))
    initial = heapq.nsmallest(resident, (k for k in future if k < split*WIDTH), key=future.get)
    banks = [set(initial), set()]
    heaps = [[(-future[k], k) for k in initial], []]
    heapq.heapify(heaps[0])
    result = [0] * len(requests)
    previous = -1
    for step, (i, il, keys) in enumerate(batches):
        if i != previous:
            banks[1].clear()
            heaps[1].clear()
            previous = i
        j = int(il >= split)
        cache, queue = banks[j], heaps[j]
        cap = borrowed if j else resident
        if len(keys) > cap:
            raise ValueError("Selected experts exceed group capacity")
        result[i] += len(keys - cache)
        cache.update(keys)
        while len(cache) > cap:
            when, victim = heapq.heappop(queue)
            if victim in cache and victim not in keys and -when > step:
                cache.remove(victim)
        for key, when in next_use.pop().items():
            heapq.heappush(queue, (-when, key))
    return result


def summarize(rows, size):
    uploads = sum(r["uploads"] for r in rows)
    return dict(uploads=uploads, bytes=uploads * size,
                hit_rate=1 - uploads / sum(r["lookups"] for r in rows),
                evictions=sum(r["evictions"] for r in rows),
                cold=rows[0]["uploads"], warm=[r["uploads"] for r in rows[1:]],
                chat=sum(r["uploads"] for r in rows[::2]), code=sum(r["uploads"] for r in rows[1::2]))


def replay(root, upstream, library, reference=None):
    m = json.loads((root / "trace.json").read_text(encoding="utf-8-sig"))
    data = (root / "routing.mct").read_bytes()
    if [r["case"] for r in m["requests"]] != ["control"] * 3 + CASES:
        raise ValueError("Calibration must contain only controls and 8 chat/code pairs")
    if len({r["input_sha256"] for r in m["requests"][3:]}) != 16:
        raise ValueError("Duplicate calibration input")
    if hashlib.sha256(data).hexdigest() != m["trace_sha256"].lower():
        raise ValueError("Trace changed")
    size, epochs = routes(data, [m["startup"]] + [r["end"] for r in m["requests"]])
    # Host tracing removes device ops and can change the compute buffer size.
    # Use the actual graph layout for predictions and for activation checks.
    layout = m
    if reference is not None:
        baseline = json.loads(reference.read_text(encoding="utf-8-sig"))
        if baseline["mode"] != "observe" or baseline["identity"] != m["identity"]:
            raise ValueError("Reference uses a different adapter")
        layout = baseline["geometry"]
    split, resident, borrowed = (layout[k] for k in ("split", "resident", "borrowed"))
    if not (0 < split < LAYERS and 256 <= resident <= WIDTH * split
            and 256 <= borrowed <= WIDTH * (LAYERS - split)):
        raise ValueError("Invalid cache geometry")
    engine = tuner(upstream)
    if hashlib.sha256(library.read_bytes()).hexdigest() != m["identity"]["library"].lower():
        raise ValueError("Ranking library changed")
    lib = ctypes.CDLL(str(library.resolve()))
    geometry = split, resident, borrowed
    control = simulate(engine, epochs[:4], *geometry)
    recorded = ([433, 1730, 637, 637] if geometry == (28, 1535, 632) and
                m.get("context") == 32768 and all(
                    row["input_sha256"].lower() == "60dc21efcd62f6a5c5a2b9db985cc4d3546bfe89e5278ba702c841a7132e7e6a" and
                    row["output_sha256"].lower() == "999f60f53d900443b0964f4b57ed2793a35def335c7854e8c747c1928a6dabb5"
                    for row in m["requests"][:3]) else None)
    matched = recorded == [row["uploads"] for row in control]
    calibration = epochs[4:]
    # Two folds. Each ranking is learned from the opposite half only.
    report = {}
    for mode in ["reference", *MODES]:
        rows = []
        for start in (0, 8):
            train = calibration[8:] if not start else calibration[:8]
            scores = frequencies(train)[:split * WIDTH]
            plan = None if mode == "reference" else rank(lib, scores, resident, mode)
            tested = [epochs[0], *calibration[start:start + 8]]
            rows.extend(simulate(engine, tested, *geometry, plan)[1:])
        report[mode] = summarize(rows, size)
        report[mode]["cold"] = [rows[0]["uploads"], rows[8]["uploads"]]
        report[mode]["warm"] = [r["uploads"] for i, r in enumerate(rows) if i not in (0, 8)]
    oracle = sum(sum(belady(calibration[i:i + 8], *geometry)) for i in (0, 8))
    winner = min(MODES, key=lambda mode: report[mode]["bytes"])
    scores = frequencies(calibration)
    candidate_plan = rank(lib, scores[:split*WIDTH], resident, winner)
    candidate_control = simulate(engine, epochs[:4], *geometry, candidate_plan)
    summary = dict(control=control, control_uploads=sum(row["uploads"] for row in control),
                   control_matches_recorded=matched, candidate_control=candidate_control,
                   avoided_vs_recorded=3437-sum(r["uploads"] for r in candidate_control) if matched else None,
                   policies=report, belady_minimum=oracle, candidate=winner,
                   beats_reference=report[winner]["bytes"] < report["reference"]["bytes"])
    profile = dict(version=1, identity=m["identity"], split=split, resident=resident, borrowed=borrowed,
                   policy=winner, scores=scores, calibration_sha256=m["trace_sha256"],
                   inputs=[r["input_sha256"] for r in m["requests"][3:]])
    for name, result in [("simulation", summary), ("profile", profile)]:
        path = root / (name + ".json")
        if path.is_file() and json.loads(path.read_text(encoding="utf-8")) == result:
            continue
        with path.open("x", encoding="utf-8") as f:
            json.dump(result, f, indent=2)
    return summary


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("root", type=Path)
    cli.add_argument("upstream", type=Path)
    cli.add_argument("library", type=Path)
    cli.add_argument("--reference", type=Path)
    args = cli.parse_args()
    print(json.dumps(replay(args.root, args.upstream, args.library, args.reference)))
