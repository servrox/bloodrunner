# Bloodrunner

A staged, native inference-engine project. Milestone 1 owns the lifecycle of the existing
pinned patched llama-server from Blood, then replaces individual components only after
behavioral parity and a measured win. This is not yet a new inference kernel implementation.

## Architecture

```text
Pi / Hermes / OpenAI-compatible client
    |
    | loopback only, existing llama-server API (no proxy)
    v
pinned patched llama-server + CUDA SM 89
    ^
    | explicit process/argv, free port, health + model + context, bounded stop
Bloodrunner (Blood 0.0.25)
    |
    +-- small portable CUDA driver ABI probe: vector-add vs CPU
```

The supervisor does not install or replace the engine, weights, defaults, or other providers.
It reserves a loopback port (excludes 1337 and 18089), releases the reservation before spawn,
then requires an exact readiness marker from its **owned child** and API model/context identity.
It uses Blood's non-detached process group/Windows Job ownership, handles startup errors,
file-based cancellation, hard readiness/lifetime limits, and stops only its own child.
The Windows entry script also checks for existing inference engines, uses a per-session mutex
and a safe adaptive memory floor before loading, validates both model shards, and restores
the temporary process-only tuning environment afterward.

## Build, without installing anything

Use Blood **0.0.25**, the installed compiler's standard store, and the existing Clang.
From the isolated project directory:

```sh
# cache and query DB must be outside the checkout
export BLOODRUNNER_DB=/tmp/bloodrunner-build-db
export BLOODRUNNER_CACHE=/tmp/bloodrunner-build-cache
scripts/build.sh linux
./build/bloodrunner cuda-probe
```

Native Windows x64 cross-build using the existing MSVC toolset and SDK:

```sh
# The unwrapped Clang binary (not the Nix compiler wrapper).
export BLOOD_CC=/path/to/unwrapped/clang
# Existing MSVC lib/x64; Windows SDK um/x64; Windows SDK ucrt/x64
export LIB='/path/to/msvc/lib/x64;/path/to/sdk/um/x64;/path/to/sdk/ucrt/x64'
scripts/build.sh windows
```

No system install, PATH change, extra provider connection or remote is needed. The native
Windows executable emitted by Blood is PE x64; the installed native compiler itself also
reported v0.0.25. For the CUDA probe, the Windows NVIDIA driver is loaded dynamically
and JITs a 32-word SM89 PTX addition; the result is checked against CPU arithmetic.

## Native demo

Copy the built `build/bloodrunner-windows.exe` and `tests/fixture/build/bloodrunner-fixture.exe`
to a dedicated Windows output folder, preserving the `scripts/` and `tests/` layout.
Using PowerShell 7:

```powershell
.\bloodrunner.exe cuda-probe
.\tests\native-lifecycle.ps1 -Bloodrunner (Resolve-Path .\bloodrunner.exe) -Fixture (Resolve-Path .\bloodrunner-fixture.exe) -RunRoot "$PWD\fixture-run"
# Actual local model smoke, only when independent GPU preflight passes
.\scripts\start-windows.ps1 -Bloodrunner (Resolve-Path .\bloodrunner.exe) -EngineRoot '<existing pinned engine root>' -RunRoot "$PWD\model-smoke" -Context 262144 -HoldSeconds 180 -Smoke
```

The engine root is the existing local pinned native build with its `build/bin/llama-server.exe`,
`cuda-12.9.1/bin`, `weights`, and `presets/rtx-3060/draft_vocab.txt`. The start script reserves
at least the established 8,500 MiB free VRAM before starting and computes the expert cache
from the actual free memory, capped at 5,200 MiB. It retries only confirmed startup OOM with
smaller cache, up to three attempts. No other workload is stopped. Run without `-Smoke` for
a bounded interactive local server; create the named `stop` file to unload. No new API
authentication is added; the service is only reachable on local loopback.

After a real server is ready and independently verified, test clients separately from the
existing WSL installation, using only the reported loopback URL and a disposable home:

```sh
python3 -B tests/client-smoke.py pi http://127.0.0.1:PORT/v1 --context 262144
python3 -B tests/client-smoke.py hermes http://127.0.0.1:PORT/v1 --context 262144
```

A client will refuse an unreachable/wrong endpoint, a different model, wrong context, or
reserved port. No existing profile, token, hooks, external model fallback or benchmark.
Hermes uses safe mode and an empty toolset. Pi runs offline with a temporary profile,
disabled built-ins and MCP, and only the in-memory ping extension. Its RPC test requires
streamed text, a successful ping, an aborted generation and a fresh correct response.
Run `python3 -B tests/pi-fixture.py` with Pi 1.12.0 to check the client against a synthetic
loopback server. Pi also passed with the real model at 32K. Hermes remains untested. Do not expose a listener to LAN or change networking if WSL cannot
reach Windows loopback.

## Test status (2026-12-29)

- Native Windows x64 Blood executable: **pass**.
- Native Windows CUDA (actual RTX 4070, SM 8.9): **32/32** CPU/GPU vector-add words match.
- Blood typecheck: **pass**; six unit tests **pass**.
- Linux x64 build: **pass**. WSL CUDA library missing from the default loader path;
  adding the installed WSL driver library path returned CUDA result 304. No Linux GPU
  result claimed; Windows native proof is separate.
- Final native synthetic lifecycle, with executable and model paths containing spaces:
  start/stop, restart, failed startup, cancellation during loading **4/4 pass**; verified
  owned PID and listening port, process disappearance and release.
- Both original model shards matched the handover SHA-256 values in order.

### Windows 32K and 256K smoke

On 2026-12-29, the RTX 4070 (SM 8.9) loaded both verified Heretic v3 shards on the first attempt.
In two separate runs the server reported `qwen4-35b-a3b-uncensored` with 32,768 and 262,144 tokens of capacity. Both runs passed on the first attempt.
Short requests returned exactly `OK` in plain chat and via SSE through `[DONE]`.
The model requested one `ping` call with integer value 7. The test inspected the arguments without executing a tool.
The owned child exited, its listener disappeared and the wrapper returned exit code 0.

| Run detail | Observed value |
|---|---|
| Scripts | `d0500aeb29c3e61d012f35872afc68040b93dbee` |
| Alpha.1 supervisor SHA-256 | `6750a35417d52906f9e3f11839a9797c462ae559b2653fa408765ca5958dcb56` |
| Patched server SHA-256 | `5bae72f3d17980b7ff81c7eaa166c20b0cf627b358363987f178def91229b70d` |
| 32K free VRAM before checks / at launch / after shutdown | 8,891 / 9,027 / 8,990 MiB |
| 256K free VRAM before checks / at launch / after shutdown | 9,778 / 9,691 / 10,336 MiB |
| Adaptive expert cache (32K / 256K) | 2,240 / 2,880 MiB |

A separate Windows run with Pi in WSL passed the 32K client test, including streamed
text, an in-memory ping, generation cancellation, a correct follow-up and shutdown.
The [first paired comparison](docs/comparison.md#first-rtx-4070-pair) used the same
supervisor build. Full-window retrieval, restart testing and repeatability remain open.

See [reuse and provenance](docs/reuse.md) and [benchmark plan](docs/comparison.md).
