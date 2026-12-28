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
