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

The script extracts the pinned source file from Git, applies the adapter in the new directory, then builds the Blood 0.0.25 DLL, import library and ABI header. In PowerShell 7.4 or newer with the x64 developer environment loaded, run the following from that directory. Use Windows paths for the same source, its build directory and the CUDA toolkit root.

~~~powershell
./link.ps1 -Source $source -Build $build -Cuda $cuda
~~~

The linker takes the adapted object before the original static archive. Keep `br_expert.dll` next to the new `llama-server.exe`. The two files are private test artifacts. Use the original executable for rollback.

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
