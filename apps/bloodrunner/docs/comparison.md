# Controlled comparison protocol

## RTX 4070 draft comparison

On January 2, 2027, the fastest tested draft limit was **3**. The patched server reached the same speed when launched directly with that setting. This is a configuration gain on one synthetic prompt. The comparison found no repeatable throughput benefit from the supervisor itself.

Each cell shows median decode tokens/s for the direct server followed by the supervised server. Both orders used independent launches, one warmup, and three measured completions per launch. The reference used draft 2 except in the matched replay.

| Supervised draft limit | Direct first | Decode change | Supervised first | Decode change |
|---|---:|---:|---:|---:|
| 1 | 170.76 → 149.61 | −12.38% | 162.34 → 144.24 | −11.15% |
| 2 (control) | 162.94 → 165.67 | +1.67% | 161.84 → 166.25 | +2.73% |
| 3 | 168.83 → 225.03 | +33.29% | 164.62 → 220.19 | +33.76% |
| 4 | 169.18 → 205.78 | +21.64% | 165.15 → 198.52 | +20.20% |
| 3 (both engines) | 228.71 → 226.55 | −0.94% | 229.39 → 229.53 | +0.06% |

With draft 3 against draft 2, median total request time fell by 11.96% and 10.02%. Time to first token changed by −0.46% and +1.44%. Across both orders, decode improved by 33.52% and median total time fell by 11.00%. Draft 3 had 100% acceptance on this particular repeated workload. Other prompts can change the best setting.

All 60 measured completions had identical output token IDs. Each launch used the same Windows build, driver, model, 2,496 MiB cache, batch sizes and thread counts as the [December baseline](#first-rtx-4070-pair). The scripts at `5cfd83bf10c7f2c2e72d7517c561c2f566e97d5f` recorded the 2,048-token prompt and 128-token response in the 32,768-token window by digest. Median decode clocks were 2,820–2,835 MHz. No sampled decode power or thermal limit flag was active. This cannot explain the earlier low boundary readings.

## Short-context results

Use `-Context 32768 -Draft3` to try the measured draft limit with eight threads, batch and microbatch 4,096, and up to 2,496 MiB of expert cache. The reference profile remains the default. The largest observed gain came from draft length. The direct server reproduced that gain.

Across 36 unique pairs (216 measured completions), every output token digest matched. Each percentage below uses the geometric mean of the two launch-order ratios of medians. Positive total-time changes mean slower requests. Each row has its own control. The direct control used 2,496 MiB and eight threads unless indicated.

| Trial | Common draft limit | Decode change | Total time change |
|---|---:|---:|---:|
| Batch and microbatch 1,024 | 2 | −5.90% | +20.74% |
| Batch and microbatch 2,048 | 2 | −3.17% | +2.30% |
| 4 threads | 2 | +0.08% | +1.50% |
| 12 threads | 2 | +0.63% | +1.91% |
| 2,752 MiB | 2 | +3.02% | −0.91% |
| 2,880 MiB | 2 | +0.62% | +0.96% |
| 3,008 MiB | 2 | +0.64% | −0.10% |
| 2,752 MiB | 3 | −0.47% | +3.63% |
| 2,752 MiB, 12 threads | 3 | −1.86% | +1.53% |
| 3,008 MiB | 3 | +0.33% | +0.39% |
| 3,008 MiB, 12 threads | 3 | +0.22% | −0.03% |

The best isolated cache and thread settings lost their advantage with draft 3. Increasing the cache to 3,008 MiB with eight threads gave a small decode gain inside the sample spread and took slightly longer end to end. At identical settings, supervised decode differed from direct execution by −0.44% at 2,496 MiB, −0.15% at 3,008 MiB and −6.01% at 2,752 MiB with twelve threads. That last replay had sample spreads of 10.95–13.38%.

Decode clock medians ranged from 1,335 to 2,835 MHz across runs. All 3,989 phase readings reported a 215 W limit. No sampled power or thermal slowdown flag was active, but the power-cap counter advanced during some prompt intervals. Compare within each pair. The traces do not establish the reason for the lower clocks. Validate different prompts and longer contexts separately.

## First RTX 4070 pair

On December 29, 2026, the patched Windows server ran first, followed by the same binary under Bloodrunner. Both used the reference preset. Each median covers three requests after one warmup, with a repeated synthetic prompt of 2,048 tokens in a 32,768-token window and 128 generated tokens. All six output token sequences matched.

| Metric | Direct | Supervised |
|---|---:|---:|
| Decode (tokens/s) | 168.57 | 160.22 |
| Prefill (tokens/s) | 1,982.22 | 1,970.59 |
| Time to first token (ms) | 1,037.35 | 1,043.45 |
| Request duration (ms) | 1,790.62 | 1,809.97 |
| Draft acceptance | 84.04% | 84.04% |

Supervised median decode was 4.96% lower. The supervised samples ranged from 155.92 to 166.18 tokens/s (6.40% of the median), compared with 167.07 to 169.21 directly (1.27%). One launch order cannot isolate supervisor overhead from run-to-run variation. Repeat in reverse order before drawing conclusions.

- Build `9cbde436c7860c243157f1799063dba48482244c`, RTX 4070, Windows driver 610.88.
- Supervisor SHA-256 `b63e6867c3fcfd9947488633f8c00f88da0f7b76bd234ff6fc4cd3ebf176e1b7`.
- Same [server and verified shards](../README.md#windows-32k-and-256k-smoke), kernel settings and draft vocabulary. Both engines reported a 2,496.22 MiB expert cache for the requested 2,496 MiB.
- Greedy sampling, seed 77, q4_0 KV, draft limit 2, batch and microbatch 4,096, eight threads.

## Measurement protocol

Obtain explicit approval for a timed idle window. Match model digests, input token IDs, sampling, output tokens, actual context occupancy and capacity, cache and speculative settings. Record TTFT, prefill/decode, total latency, RAM/VRAM, MTP acceptance, cache and PCIe, clocks, power/thermal limits and task correctness. Record hardware, driver, runtime, exact source and artifact hashes. Keep Linux/WSL and native Windows separate. Compare each incremental replacement with the same pinned reference. Historical results and target hypotheses are not current performance proof.

## Upstream RTX 3060 results

In [sudoingX’s Hermes demonstration](https://x.com/sudoingX/status/2136530030192947685), a single RTX 3060 with 12 GB of VRAM served Qwen4-35B-A3B Uncensored Heretic v3 (UD-IQ4_XS) to Hermes Agent v1.1.0. The post rounds generation speed to about 120 tokens/s with a 256K window available. The [pinned RTX 3060 measurements](https://github.com/sudoingX/qwen4-35b-mtp/tree/649abf0c5b60149034f8558efc8561bd0c250afc/rtx-3060#uncensored) distinguish two workloads on that model.

| Upstream workload | Context capacity | Decode rate |
|---|---:|---:|
| Single chat using `probe.py` | 262,144 tokens | 121.4 tokens/s |
| Retrieval with a nearly full window | 262,144 tokens | 101.8 tokens/s |

The second workload recovered all six embedded codes. Both rates describe generation after prompt processing. Neither measures time to first token or end-to-end agent latency. The often-cited 170.5 tokens/s result used the official model and a different 32K preset. All three figures come from upstream. Different prompts and settings prevent a direct comparison with the RTX 4070 pair above.

## Which settings carry over?

The [upstream presets](https://github.com/sudoingX/qwen4-35b-mtp/tree/649abf0c5b60149034f8558efc8561bd0c250afc/rtx-3060#run-it) trade GPU space between the key/value (KV) cache for context and the expert cache for model weights. The draft limit controls how many tokens MTP can propose at once.

| Launcher | Context tokens | KV type | Draft limit | Expert cache ceiling |
|---|---:|---|---:|---:|
| Upstream 32K | 32,768 | f16 | 4 | 7,424 MiB |
| Upstream 256K | 262,144 | q4_0 | 2 | 5,200 MiB |
| Bloodrunner Windows default | 32,768 or 262,144 | q4_0 | 2 | 5,200 MiB |
| Bloodrunner Windows `-Draft3` | 32,768 | q4_0 | 3 | 2,496 MiB |

The [Windows launcher](../scripts/start-windows.ps1) sizes the expert cache from free VRAM. By default the [supervisor](../server.blood) keeps the 256K KV and draft settings even for the short smoke test. Record the actual cache allocation and prompt token count alongside the requested window. Upstream’s 512K and 1M options are outside the Windows launcher’s supported inputs.

### Connecting a local client

The upstream Linux/WSL example uses port 8080. For the [Windows workflow](../../../docs/quickstart.md#run-a-model), omit `-Smoke` for an interactive session and copy the full loopback URL ending in `/v1` from `READY`. Select `qwen4-35b-a3b-uncensored` and match the reported `CTX`. Use a disposable client profile and keep external tools disabled during qualification. A local inference endpoint does not restrict where an agent’s tools can send data.

## First performance experiment

1. Verify one isolated client against the supervised endpoint, including cancellation and recovery. Keep the existing 32K and 256K smoke gates.
2. Compare the patched server directly (A) and under Bloodrunner (B). Start with 2,048 prompt tokens in a 32,768-token window. Use the same binary, model, tuning environment, actual expert cache and command arguments except for the ephemeral port. Measure steady-state decode separately from launch time. Repeat in reverse order in a second approved window if necessary.
3. If profiling shows expert transfers limit decode, test one opt-in change to the cache budget. Today the Windows launcher computes it. Move the decision into a tested Blood function with the current policy as fallback. Preserve the free-memory floor and OOM guard. Record actual cache allocation, memory pressure and retries.
4. Replay the chosen cache size directly on patched llama.cpp. If it reproduces the gain, attribute that gain to configuration selection. A faster implementation needs a win at matched settings. Require identical output IDs and no cleanup failures. Repeat across independent starts and at longer depth before changing defaults.

Use median decode tokens/s as the primary metric. Check first-token latency and total latency alongside it. Treat gains within run-to-run variation or gains that reverse with run order as inconclusive. The stock build is optional for this question.

## Run a Windows pair

Use the source checkout or a private Windows copy of the scripts and the matching new Windows executable. The published alpha.1 binary predates these commands. Verify the isolated Pi client first. Obtain a fresh approved idle window, close competing workloads and use PowerShell 7.4 or newer. The script requires 8,500 MiB free VRAM and uses 32 GiB available system RAM as a conservative benchmark preflight.

~~~powershell
$pair = @{
  Bloodrunner = "$PWD\bloodrunner.exe"
  EngineRoot = $engineRoot
  Revision = $fullBuildCommit
  IdleUntil = $approvedDeadline
  Context = 32768
  Depth = 2048
}
./scripts/paired.ps1 @pair -RunRoot "$PWD/results/forward"
~~~

The launcher runs one direct server and one supervised server sequentially. Both get the same filtered environment, validated model shards and Blood-generated flags. It stops only the owned processes. A failed launch, memory drift that invalidates a setting, cancellation or output mismatch invalidates the pair. Do not retry an OOM inside the measurement. The normal launcher retains adaptive recovery.

For confirmation use a fresh directory, the same base cache from the forward report via -CacheMiB and -Reverse. Keep the original deadline unless another window has been approved. For a manually managed run, replace -IdleUntil with -NoTimeout. This disables the run deadline and HTTP sampling timeout. Use Ctrl+C to cancel. Individual health probes and cleanup still have short limits. In timed mode, the deadline covers HTTP sampling and limits startup. File hashing and final cleanup can take additional time. No automatic WSL shutdown occurs.

| Preset | Change from reference |
|---|---|
| reference | q4_0, draft 2, batch and microbatch 4096, 8 threads |
| adaptive-cache | Add up to 256 MiB at 32K with at least 9,000 MiB free, capped at 5,200 MiB |
| adaptive-mtp | -Draft 1, 2, 3 or 4 |
| adaptive-batch | -Batch 1024, 2048 or 4096 for both batch sizes |
| adaptive-threads | -Threads 4, 8 or 12 for both thread counts |
| combined | Apply all four settings together |

Select one with -Preset. These are explicit experimental settings. Use -Replay to apply the selected settings to the direct engine too. Pair results include configuration, binary and model hashes, boundary snapshots, samples and cleanup status. Only a complete run produces pair.json and comparison.md. Keep all files private.

~~~sh
python3 scripts/compare.py --confirm results/forward/pair.json results/reverse/pair.json
~~~

Use the geometric mean of the per-order ratios of supervised to direct median decode speed. Each order contributes equally. Keep latency changes, sample spread, between-start variation and clock differences visible. Small changes remain eligible for experiments even when they fall inside the observed spread. A rank alone cannot establish a speedup. Verify by direct replay and at longer depth before considering a default change.

### Test the Blood expert scheduler

The [optional graph experiment](../../../packages/expert-schedule/README.md) keeps the CUDA kernels and tuning fixed. Both arms use a separate relinked server. Its direct mode observes cache transfers with the original schedule. The supervised mode lets Blood select one or two expert passes when the graph is built. The experiment records the DLL digest and actual schedule counts. The original executable and launch defaults remain unchanged. The separate [placement trial](expert-placement.md) changes the split between persistent and temporary cache groups while keeping both expert passes.

## Short-context tuning series

The first 2,496 versus 2,752 MiB cache experiment on January 2, 2027 yielded +1.98% median decode in both orders. The larger within-run spreads were 2.17% and 3.04%. All output IDs matched. The observed spread exceeds the gain. The identical-settings repeat gave +0.57%. Earlier and later boundary clocks differed substantially. Those readings cannot diagnose throttling during generation.

Use one study per approved Windows session. Each variant gets its own fresh direct reference with a 2,496 MiB cache, draft limit 2, batch and microbatch 4,096 and eight threads. Keep 2,048 prompt tokens, 128 generated tokens and a 32,768-token window. The reported revision identifies the build of the supervisor. Record the scripts revision alongside it when staging a newer harness.

~~~powershell
./scripts/sweep.ps1 -Study mtp -Bloodrunner "$PWD/bloodrunner.exe" -EngineRoot $engineRoot -Revision $fullBuildCommit -RunRoot "$PWD/results/mtp-forward" -IdleUntil $approvedDeadline
~~~

- `mtp` measures a control at 2 followed by draft limits 1, 3 and 4.
- `cache` requests 2,752, 2,880 and 3,008 MiB. Blood checks each exact trial budget against free memory. A failed preflight leaves prior reports intact.
- `cpu` measures batch and microbatch together at 1,024 and 2,048, then thread counts of 4 and 12 with the reference batch restored.

Add `-Reverse` in a fresh directory to reverse both the trial sequence and each pair. The same timing switches as the pair launcher apply. Use the existing confirmation command on corresponding pair files. For a combined experiment use `-Preset combined`, specify all four values including `-TrialCacheMiB`, and compare uncertain settings against their reference values separately. Repeat with `-Replay` to test attribution.

Series enable `-GpuTrace` on both candidates. One owned NVIDIA monitor requests readings every 100 ms. Its timestamps are grouped by client-observed request start, first token and response completion. Warmup and idle gaps are excluded. The prefill group includes transport overhead. Power and utilization are driver readings with their own sampling periods. Inspect the reported clock medians, power and thermal flags. A limit flag is a diagnostic observation, not proof of cause. Missing phase coverage blocks the result. Report both median decode clocks to identify potential confounding. Older reports without traces remain comparable to one another.

### Select settings for a combined experiment

On the analysis host, pass the traced pair files from one forward and reverse series per study. For example, from the app directory in zsh:

~~~sh
python3 -B scripts/compare.py --select results/{mtp,cache,cpu}-{forward,reverse}/*/pair.json
~~~

Selection groups the actual profiles by the one setting changed from the reference, checks workload and artifact identity, and excludes the control. Rank each setting against the unchanged reference. Keep the highest observed relative speed, breaking ties by more launch orders and then the smaller setting. Single-order estimates are provisional. A sign reversal or a gain within the sample spread merits an independent repeat. Old untraced pairs still work with `--confirm`.

The proposed arguments are starting points for an experiment. Measure them with the same base cache (2,496 MiB), GPU trace and both launch orders. Then run the same pair with `-Replay` in both orders to separate configuration effects from implementation gains. Selection alone neither changes defaults nor establishes a combined speedup.

## Manual Windows measurement

Use the source checkout with PowerShell 7.4 or newer. First qualify real chat, streaming, tools, shutdown and one local client. Obtain a separate idle window of at most ten minutes. Keep a single absolute deadline across all runs in that window. Stop if another workload appears. Never start multiple engines together.

1. Prepare one candidate at a time with the same two verified shards, model alias, CUDA runtime, context, KV type, cache allocation, draft limit, threads and batches. Record the actual command, source revisions, binary and shard digests, tuning flags and free memory in a private run directory. Keep the supervisor alive without smoke mode for the Bloodrunner run. For a direct server, verify the listener owner independently.
2. Set the variables below from that run. Use the actual engine PID and a fresh output directory. Set the revision to the full candidate commit. The labels identify operator-selected runs. The script does not launch, reconfigure or stop a server.
3. Run from apps/bloodrunner. Choose the same depth for all candidates. The default is 2,048 input tokens. Other depths are 32,000, 64,000 and 256,000 when capacity permits.

~~~powershell
./scripts/benchmark.ps1 -Candidate bloodrunner -Port $port -ExpectedPid $enginePid -Context 32768 -Revision $revision -RunRoot $newReportDirectory -IdleUntil $approvedDeadline
~~~

Stop the owned server after each run. Check exit status, PID, listener and free VRAM before starting another. Use the same command with the patched label and optionally the stock label on their respective endpoints. If stock lacks a required flag or timing field, omit it and record the limitation.

Each run uses one warmup and three measured greedy completions of 128 tokens on a repeated synthetic prompt. The client times the first streamed token ID and the whole response. The engine supplies prefill and decode rates. Missing draft counts mean unknown acceptance. GPU readings and engine working sets are boundary snapshots, so they cannot establish peak usage. An expired deadline cancels HTTP work. Server lifetime is controlled separately by the launcher.

After checking the recorded settings, generate a Markdown table with Python 3 on the analysis host.

~~~sh
python3 scripts/compare.py patched/result.json bloodrunner/result.json
# Optional three-way comparison
python3 scripts/compare.py stock/result.json patched/result.json bloodrunner/result.json
~~~

The comparison rejects changed token sequences, different hardware or driver identifiers, and different engine hashes for the patched and supervised pair. Identical outputs on this synthetic workload do not establish answer quality. Keep reports outside Git.
