# Experimental Blood expert scheduler

This opt-in experiment builds a separate Windows server from the [pinned reference](../llama-cpp-patched/README.md). The regular launcher, reference checkout, original server and model files stay unchanged.

The CUDA graph normally overlaps the cached expert pass with host uploads, then runs a second pass for misses. When few uploads remain, that second pass and its merge may cost more than the overlap saves. The [Blood policy](schedule.blood) estimates uploads per layer from the last completed device interval in each cache group. It selects a single pass when the group had enough history and the estimated count is at most one. This is a hypothesis for eight selected experts and one to four tokens per microbatch. Larger batches, cold groups and busier groups retain the split. Bias, LoRA and CPU-share paths keep their existing behavior.

The [adapter](graph.patch) reads counters at the engine's existing cache download and calls Blood while building a graph. A reused graph keeps its decision. No new GPU synchronization or per-token host request is required. The single pass waits for **all** the existing fills and uses the complete slot list. Expert choice, eviction, weight transfers and CUDA kernels stay under the pinned engine's control. An invalid result falls back to the existing schedule and invalidates the experiment.

## Build a separate server

Use the Windows x64 static Ninja build in the [reference recipe](../llama-cpp-patched/README.md), including the matching object files, headers and CUDA libraries. The adapter targets this layout only. Use the same MSVC x64 developer environment and CUDA toolkit as that build. Keep the upstream MIT [license](../llama-cpp-patched/LICENSE) with any derivative.

From the repository root in WSL, set the Windows cross-build variables from the [Blood build](../../apps/bloodrunner/README.md#build-without-installing-anything). Set `source_dir` to the pinned upstream checkout and `stage` to a new, private Windows-accessible path outside either checkout.

~~~sh
export BLOODRUNNER_DB="$(mktemp -d)/blood"
export XDG_CACHE_HOME="$(mktemp -d)"
packages/expert-schedule/prepare.sh "$source_dir" "$stage"
~~~

The script extracts the pinned cache and server context sources from Git, applies the adapters in the new directory, then builds the Blood 0.0.25 DLL, import library and ABI header. In PowerShell 7.4 or newer with the x64 developer environment loaded, run the following from that directory. Use Windows paths for the same source, its build directory and the CUDA toolkit root.

~~~powershell
./link.ps1 -Source $source -Build $build -Cuda $cuda
~~~

The linker takes the adapted objects before their original static archives. On both arms the [stream adapter](stream-ids.patch) retains pending token IDs across incomplete UTF-8 characters and emits any trailing IDs in the final event. The benchmark still requires exactly 128 IDs. Keep `br_expert.dll` next to the new `llama-server.exe`. The two files are private test artifacts. Use the original executable for rollback.

## Run a matched experiment

Follow the [Windows pair preflight](../../apps/bloodrunner/docs/comparison.md#run-a-windows-pair) with the original engine root. Point `$expertServer` to the separate executable. Use a fresh directory per order.

~~~powershell
$trial = @{
  Bloodrunner = $supervisor
  Revision = $supervisorRevision
  EngineRoot = $engineRoot
  ExpertServer = $expertServer
  Context = 32768
  Depth = 2048
  CacheMiB = 2496
  Preset = 'adaptive-mtp'
  Draft = 3
  Replay = $true
  GpuTrace = $true
  NoTimeout = $true
}
./scripts/paired.ps1 @trial -RunRoot "$results/forward"
./scripts/paired.ps1 @trial -Reverse -RunRoot "$results/reverse"
~~~

Run these commands from the app directory. Use `IdleUntil` instead of `NoTimeout` for a bounded session. Record the adapter revision separately. Both arms run **the same relinked executable and DLL**. The direct arm sets `LLAMA_KOPT_BR_EXPERT=observe` to keep the original schedule with telemetry. The supervised arm sets it to `adaptive`. Omitting `-ExpertServer` uses the normal reference server.

~~~sh
python3 -B scripts/compare.py --confirm "$results/forward/pair.json" "$results/reverse/pair.json"
~~~

Inspect token parity, clock medians, latency, throughput and the actual single-pass counts. Counters include warmup and only completed downloads. Process termination can omit the last interval. Bytes count the payload of uploaded experts, not measured PCIe bandwidth. A control on the original binary helps check relinking and supervisor overhead. Do not infer a scheduling benefit from a run with no single-pass activity or attribute a noisy difference to Blood.

## Preserve experts across prefill

The [placement study](../../apps/bloodrunner/docs/expert-placement.md) isolates the effect of keeping more layers in persistent storage. Add `-ResidentSlotsPerLayer 44` to **both** pair commands with fresh result paths. This switches the supervised arm from adaptive scheduling to placement only. The direct arm observes the original split. Both keep the two-pass computation.

Blood divides the persistent slot count by the requested average and rounds down to obtain the desired number of persistent layers. This sizes the group without imposing per-layer quotas. The remainder goes to the borrowed group, always retaining enough layers to use every borrowed slot. The policy never increases the number of borrowed layers. Invalid plans leave the original split in place. The comparison rejects an inactive experiment, a changed slot budget, a different target across starts or unequal recorded coverage.

With 40 layers of 256 experts, 1,535 persistent slots and 632 borrowed slots, the original split is 28 persistent and 12 borrowed. A target of 44 gives 34 and 6. A second experiment with `-ResidentSlotsPerLayer 40` gives 37 and 3. Two layers could hold only 512 borrowed experts. Use separate forward and reverse pairs for each target.

## Local frequency profiles

The optional profile path uses the same server build and DLL on both arms. Blood ranks individual experts in the persistent group. It leaves the borrowed banks and the CUDA kernels unchanged. The native adapter uploads contiguous runs of the selected weights during the existing warmup and updates the slot map and scales at the same offsets. Preferred entries start at a recency/frequency score of four. At an existing device download, any weaker preferred entries still in the cache get that score again. Their last-use clocks are preserved. No slot is locked. The original eviction policy still handles new experts.

The frequency policy ranks all persistent experts by activation count. The layer-balanced policy selects one expert per layer per round. Hybrid policies prefer 25%, 50% or 75% of the slots by global rank and warm the remaining dynamic slots in reference order. Ties favor smaller layer and expert IDs. Every variant uses the same slot count. This is a soft preference, so an infrequently used selection can leave the cache.

### Calibration and validation

Use a fresh private directory on Windows. The prepare step extracts the upstream MIT simulator from the pinned commit. The replay verifies its digest and reuses only the ClassLRU implementation. Python 3.11 or newer is required for analysis. Interactive model serving needs neither Python nor the calibration trace.

From the Windows copy of the app in PowerShell 7.4 or newer, set the paths and supervisor revision as in the paired experiment. The revision is the full commit used to build the supervisor. Record the adapter and scripts revision separately.

~~~powershell
$study = @{
  Bloodrunner = $supervisor
  Revision = $supervisorRevision
  EngineRoot = $engineRoot
  ExpertServer = $expertServer
  Python = $python
  RunRoot = $privateStudyDirectory
}
./scripts/expert-series.ps1 @study -RequireWslOffline
~~~

The operator must arrange an approved idle window. The script never shuts down WSL. Use the switch for an isolated Windows run. After an interruption use the same arguments with `-Resume`. The runner keeps accepted pairs, ignores incomplete attempts and allocates new result directories. Keep the same artifacts and configuration for a resumed series. A `cancel` file in the study directory stops the series between launches.

For each context capacity, the reference smoke records actual device geometry. A separate direct run with `expert-study.ps1 -CollectExpertTrace` writes private MCT1 routing records and byte boundaries. Three original synthetic prompts check the prior 3,437-upload result, including server warmup. The report estimates avoidable uploads only if the control tokens, split and interval counts match. Host tracing disables in-graph lookup. Timing data from that run is excluded. The trace covers cached microbatches only. It cannot measure all prefill traffic or PCIe bandwidth.

The simulator trains on four German chats and four coding tasks and scores the other four of each, then swaps halves. Each task contributes equally to frequency counts. At each large prefill the borrowed bank loses its slots and retains its use history. The reference, five candidates and an optimistic Belady bound share the routing records. Belady gets optimal free initial persistent contents and no free refills of borrowed memory. The lowest upload volume selects the experimental candidate, even if the reference wins. `beats_reference` records this distinction. Only the sixteen calibration tasks supply the final scores.

The timed comparison uses four new tasks per category at 2,048 input tokens. It runs three independent pairs per launch order. Longer validation uses two held-out tasks per category and one pair per order at 32,000 and 64,000 tokens, with capacities of 32,768 and 262,144 respectively. The long contexts repeat synthetic background records to fill the window. They test performance and token parity, not long-range reasoning. Every case requests 128 tokens with greedy sampling and seed 77. An extra request outside the timed windows flushes the last cache counters. Reported uploads include startup and warmup. GPU and RAM readings are sampled.

`summary-*.json` reports equal-weight geometric means of per-task ratios, starts and launch orders. Positive time changes mean slower requests. Check first-token and total latency, consistency, clock differences and exact output parity before considering a gain. Default settings stay unchanged.

### Use a local profile

With a matching experimental build, add these arguments to the [normal 32K Windows launcher](../../docs/quickstart.md#run-a-model).

~~~powershell
./scripts/start-windows.ps1 -Bloodrunner $supervisor -EngineRoot $engineRoot -Context 32768 -Draft3 -ExpertServer $expertServer -ExpertProfile $profilePath -ExpertPolicy auto -RunRoot $freshRun -Smoke
~~~

Use the accepted 32K calibration directory's `profile.json`. Policies are `auto`, `reference`, `frequency`, `layer-balanced`, `hybrid-25`, `hybrid-50` and `hybrid-75`. A missing or mismatched profile uses reference behavior. The launcher checks both shards, vocabulary, executable, DLL, supervisor, context, tuning and kernel settings. Native code also checks layout. Remove the expert arguments for full rollback. The preview does not distribute an experimental server, local profile, weights or traces.
