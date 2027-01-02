<div align="center">

# ![Bloodrunner](docs/assets/bloodrunner.png)

**Local inference. Native execution. Measured performance.**

[Download EXE](https://github.com/servrox/bloodrunner/releases/download/v0.1.0-alpha.1/bloodrunner.exe) · [Download ZIP](https://github.com/servrox/bloodrunner/releases/download/v0.1.0-alpha.1/bloodrunner-windows-x64.zip) · [Release notes](https://github.com/servrox/bloodrunner/releases/tag/v0.1.0-alpha.1) · [Quickstart](docs/quickstart.md) · [Benchmarks](apps/bloodrunner/docs/comparison.md) · [Build from source](apps/bloodrunner/README.md)

`Windows x64`  ·  `CUDA / NVIDIA`  ·  `Blood 0.0.25`  ·  `Experimental`

</div>

Bloodrunner is an experimental inference-engine project built in [Blood](https://github.com/anomalyco/blood). The goal is to make local LLM workloads fast and predictable without discarding the kernels that already work. Today, the native Blood executable supervises a pinned, patched llama.cpp engine. Individual components will move into Blood only when tests and paired benchmarks justify the rewrite.

## Try it in 30 seconds

1. Download [bloodrunner.exe](https://github.com/servrox/bloodrunner/releases/download/v0.1.0-alpha.1/bloodrunner.exe) or the [preview ZIP](https://github.com/servrox/bloodrunner/releases/download/v0.1.0-alpha.1/bloodrunner-windows-x64.zip).
2. Open PowerShell in the download folder.
3. Run:

```powershell
.\bloodrunner.exe cuda-probe
```

On our RTX 4070, the result was:

```text
CUDA_OK SM=8.9 WORDS=32 CPU_MATCH=true
```

No compiler, Python, GGUF, or inference engine is required for this probe. Windows x64, a compatible NVIDIA driver, and the Microsoft Visual C++ x64 runtime are required. The preview ZIP also contains a double-click probe launcher and a synthetic lifecycle demo. This is a GPU correctness smoke test, **not an LLM inference benchmark**.

## Run a model

The Windows launcher targets **Qwen4-35B-A3B Uncensored Heretic v3 (UD-IQ4_XS)** on an RTX 4070 with 12 GB of VRAM. The patched server keeps mixture-of-experts weights in system RAM and caches active experts on the GPU. Multi-token prediction (MTP) lets the model propose several tokens for verification in one pass.

Follow the [Windows quickstart](docs/quickstart.md#run-a-model) with the patched server and both local GGUF shards. Start with `-Context 32768 -Smoke`. For the longer agent workload, use `-Context 262144` with a fresh run directory. Both runs require at least 8,500 MiB of free VRAM. Both context sizes passed the Windows smoke test with short prompts.

With a current build, add `-Draft3` to the 32K command to try the [measured short-context profile](apps/bloodrunner/docs/comparison.md#short-context-results). The alpha.1 preview predates this option.

See [sudoingX’s RTX 3060 results and the Windows preset differences](apps/bloodrunner/docs/comparison.md#upstream-rtx-3060-results) for how context occupancy affects generation speed.

```text
Client (Pi, Hermes, any OpenAI-compatible client)
                |
          local HTTP API
                |
       pinned llama-server + CUDA
                ^
       Bloodrunner supervisor
```

Model weights and CUDA runtime libraries are not bundled. The preview does not claim standalone model inference.

## What works today

| Capability | Status |
|:--|:--|
| Native Windows x64 executable | Verified |
| RTX 4070 CUDA arithmetic | 32/32 exact CPU matches |
| Blood unit tests | 8/8 passed |
| Native synthetic start, stop, restart, failure and cancellation | 4/4 scenarios passed |
| Linux x64 build | Verified |
| [Windows 32K and 256K real-model smoke](apps/bloodrunner/README.md#windows-32k-and-256k-smoke) | Chat, SSE, tool call and shutdown passed |
| Local agent integration | Pi streaming, ping, cancellation and recovery passed at 32K |
| [RTX 4070 draft comparison](apps/bloodrunner/docs/comparison.md#rtx-4070-draft-comparison) | Draft 3 improved decode by 33% over draft 2 on one synthetic workload. Direct llama.cpp matched it with draft 3. |

The reference is [sudoingX's patched llama.cpp](packages/llama-cpp-patched/README.md), pinned to an exact revision with reproducible MSVC fixes. Its upstream [Qwen4 MTP experiments](https://github.com/sudoingX/qwen4-35b-mtp/tree/649abf0c5b60149034f8558efc8561bd0c250afc) motivate our benchmark design, not our performance claims. See [the comparison protocol](apps/bloodrunner/docs/comparison.md) for controlled A/B testing.

## <img src="docs/assets/mark.svg" width="28" alt=""> Repository

| Path | Purpose |
|:--|:--|
| [apps/bloodrunner](apps/bloodrunner/) | Native Blood application and tests |
| [packages/llama-cpp-patched](packages/llama-cpp-patched/) | Reproducible, pinned reference engine and patch series |
| [apps/site](apps/site/) | Future independent project website |
| [docs](docs/) | Quickstart, architecture, development decisions |

[Architecture](docs/architecture.md) · [Engineering setup](docs/setup-prompt.md) · [Reuse and attribution](apps/bloodrunner/docs/reuse.md)

Early prototype, not production-ready. The supervisor has no demonstrated speed advantage at matched settings. No weights, credentials, private configuration or binaries are committed to Git. Third-party components retain their original licenses; the project-level distribution license is pending.
