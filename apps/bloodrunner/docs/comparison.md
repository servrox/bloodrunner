# Controlled comparison protocol

No Bloodrunner throughput result has been qualified yet. First achieve real native Windows model parity, chat, streaming, tools and client acceptance. Then obtain explicit approval for a bounded timed idle window; complete both sides before repeats. Match model digests, input token IDs, sampling, output tokens, actual context occupancy and capacity, cache and speculative settings. Record TTFT, prefill/decode, total latency, RAM/VRAM, MTP acceptance, cache and PCIe, clocks, power/thermal limits and task correctness. Record hardware, driver, runtime, exact source and artifact hashes. Keep Linux/WSL and native Windows separate. Compare each incremental replacement with the same pinned reference. Historical results and target hypotheses are not current performance proof.

## Upstream RTX 3060 results

In [sudoingX’s Hermes demonstration](https://x.com/sudoingX/status/2136530030192947685), a single RTX 3060 with 12 GB of VRAM served Qwen4-35B-A3B Uncensored Heretic v3 (UD-IQ4_XS) to Hermes Agent v1.1.0. The post rounds generation speed to about 120 tokens/s with a 256K window available. The [pinned RTX 3060 measurements](https://github.com/sudoingX/qwen4-35b-mtp/tree/649abf0c5b60149034f8558efc8561bd0c250afc/rtx-3060#uncensored) distinguish two workloads on that model.

| Upstream workload | Context capacity | Decode rate |
|---|---:|---:|
| Single chat using `probe.py` | 262,144 tokens | 121.4 tokens/s |
| Retrieval with a nearly full window | 262,144 tokens | 101.8 tokens/s |

The second workload recovered all six embedded codes. Both rates describe generation after prompt processing. Neither measures time to first token or end-to-end agent latency. The often-cited 170.5 tokens/s result used the official model and a different 32K preset. All three figures come from upstream. Bloodrunner has no measured RTX 4070 inference rate yet.

## Which settings carry over?

The [upstream presets](https://github.com/sudoingX/qwen4-35b-mtp/tree/649abf0c5b60149034f8558efc8561bd0c250afc/rtx-3060#run-it) trade GPU space between the key/value (KV) cache for context and the expert cache for model weights. The draft limit controls how many tokens MTP can propose at once.

| Launcher | Context tokens | KV type | Draft limit | Expert cache ceiling |
|---|---:|---|---:|---:|
| Upstream 32K | 32,768 | f16 | 4 | 7,424 MiB |
| Upstream 256K | 262,144 | q4_0 | 2 | 5,200 MiB |
| Bloodrunner Windows | 32,768 or 262,144 | q4_0 | 2 | 5,200 MiB |

The [Windows launcher](../scripts/start-windows.ps1) sizes the expert cache from free VRAM. The [supervisor](../server.blood) keeps the 256K KV and draft settings even for the short smoke test. Record the actual cache allocation and prompt token count alongside the requested window. Upstream’s 512K and 1M options are outside the Windows launcher’s supported inputs.

### Connecting a local client

The upstream Linux/WSL example uses port 8080. For the [Windows workflow](../../../docs/quickstart.md#run-a-model), omit `-Smoke` for an interactive session and copy the full loopback URL ending in `/v1` from `READY`. Select `qwen4-35b-a3b-uncensored` and match the reported `CTX`. Use a disposable client profile and keep external tools disabled during qualification. A local inference endpoint does not restrict where an agent’s tools can send data.

## First performance experiment

1. Verify one isolated client against the supervised endpoint, including cancellation and recovery. Keep the existing 32K and 256K smoke gates.
2. Compare the patched server directly (A) and under Bloodrunner (B). Start with 2,048 prompt tokens in a 32,768-token window. Use the same binary, model, tuning environment, actual expert cache and command arguments except for the ephemeral port. Measure steady-state decode separately from launch time. Repeat in reverse order in a second approved window if necessary.
3. If profiling shows expert transfers limit decode, test one opt-in change to the cache budget. Today the Windows launcher computes it. Move the decision into a tested Blood function with the current policy as fallback. Preserve the free-memory floor and OOM guard. Record actual cache allocation, memory pressure and retries.
4. Replay the chosen cache size directly on patched llama.cpp. If it reproduces the gain, attribute that gain to configuration selection. A faster implementation needs a win at matched settings. Require identical output IDs and no cleanup failures. Repeat across independent starts and at longer depth before changing defaults.

Use median decode tokens/s as the primary metric. Check first-token latency and total latency alongside it. Treat gains within run-to-run variation or gains that reverse with run order as inconclusive. The stock build is optional for this question.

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
