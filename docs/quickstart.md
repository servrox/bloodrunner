# Quickstart

## Windows: probe your GPU

Download `bloodrunner.exe` or the Windows preview ZIP from [Releases](https://github.com/servrox/bloodrunner/releases). Extract the ZIP before running it.

- Windows 10/11 x64, compatible NVIDIA driver and Microsoft Visual C++ x64 runtime.
- No model download, CUDA toolkit, compiler or Python required for the CUDA probe.
- Run `.\bloodrunner.exe cuda-probe` in PowerShell, or double-click `probe.cmd` inside the ZIP. It prints a correctness result, keeps the window open and returns a nonzero exit code if the check fails.

Expected on the qualified RTX 4070: `CUDA_OK SM=8.9 WORDS=32 CPU_MATCH=true`. Another architecture is not yet qualified. This tests a small CUDA kernel against CPU arithmetic, not LLM speed.

Compare the SHA-256 of the file with the published `SHA256SUMS.txt` before running:

```powershell
Get-FileHash .\bloodrunner.exe -Algorithm SHA256
```

The optional synthetic process lifecycle test uses the included fixture and Windows PowerShell 7:

```powershell
.\tests\native-lifecycle.ps1 -Bloodrunner (Resolve-Path .\bloodrunner.exe) -Fixture (Resolve-Path .\bloodrunner-fixture.exe) -RunRoot "$PWD\fixture-run"
```

Use a new run directory on every attempt. This does not load a real model.

## Run a model

**Current experimental preset only:** NVIDIA SM 8.9, RTX 4070-class 12 GB with at least 8,500 MiB free VRAM, existing pinned patched llama-server, CUDA 12.9 runtime and the exact two model shards. This is not a generic model selector.

1. Prepare the engine directory as explained in the [pinned reference build](../packages/llama-cpp-patched/README.md) and [full prototype instructions](../apps/bloodrunner/README.md). Place the matching GGUF and preset files in the documented directory layout. Weights and runtime DLLs are intentionally not shipped.
2. Open PowerShell 7 in the extracted ZIP and run:

```powershell
.\scripts\start-windows.ps1 -Bloodrunner (Resolve-Path .\bloodrunner.exe) -EngineRoot 'C:\path\to\engine' -RunRoot "$PWD\run-01" -Context 32768 -HoldSeconds 180 -Smoke
```

The preflight stops before launch if the hardware, required files, model hashes or available memory are wrong. It refuses to interrupt an existing engine. The printed `READY` line carries a loopback URL and a stop-file path. `-Smoke` requests one real chat/stream/tool test and shuts down the owned process. The [32K and 256K Windows smoke tests](../apps/bloodrunner/README.md#windows-32k-and-256k-smoke) passed using the alpha.1 executable and the updated scripts from commit `d0500ae`. The original alpha.1 ZIP contains earlier checks. These tests used short prompts. Full-window retrieval remains unverified.

To try the short-context profile with an executable built from this checkout, add `-Draft3` to the 32K command above and use a new run directory. This selects a draft limit of 3, batch and microbatch of 4,096, eight threads and an expert cache capped at 2,496 MiB. The launcher can shrink the cache when VRAM is tight. Omit the switch for the original draft limit of 2. The alpha.1 release predates this option.

For interactive use after a successful smoke test, omit `-Smoke` for a bounded interactive server and point your local OpenAI-compatible client at the actual printed URL; never assume a fixed port. Create the reported stop file to end the run.

## Build and contribute

- [Build the Blood application](../apps/bloodrunner/README.md)
- [Build the pinned reference](../packages/llama-cpp-patched/README.md)
- [Controlled comparison protocol](../apps/bloodrunner/docs/comparison.md)

Record source revision, model hash, settings, hardware, correctness and actual measured timing. Do not mix upstream reference numbers with the rewrite.

## Package an existing Windows build

From the repository root, after building and qualifying the two native executables:

```sh
python3 apps/bloodrunner/scripts/package-preview.py --exe /path/to/bloodrunner.exe --fixture /path/to/bloodrunner-fixture.exe --out /path/to/new-release-dir
```

The recipe outputs one executable, a verified ZIP and SHA-256 checksums. It copies only an explicit allowlist; it never downloads or bundles model weights or driver libraries. Keep the existing source revision and native test evidence with every release.
