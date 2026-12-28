# Bloodrunner

A high-performance local inference engine in development, written in [Blood](https://github.com/anomalyco/blood). The first milestone is a native Blood supervisor around a reproducibly pinned CUDA llama.cpp backend, not yet a full rewrite.

## Monorepo

| Component | Purpose |
| --- | --- |
| [packages/llama-cpp-patched](packages/llama-cpp-patched/) | Reproducible reference engine: upstream revision, MSVC/CUDA patch, native build settings and attribution. |
| [apps/bloodrunner](apps/bloodrunner/) | Native Blood application and incremental engine replacement; currently supervises the pinned llama-server. |
| [apps/site](apps/site/) | Future independent static project site; no framework or deployment dependency in the inference path. |

```mermaid
flowchart LR
  Client[OpenAI-compatible clients] -->|local API| Baseline[Patched llama.cpp reference]
  Blood[Bloodrunner] -->|owned lifecycle| Baseline
  Blood -->|later parity-gated components| Native[Native Blood inference]
  Evidence[Versioned test contracts and results] --> Baseline
  Evidence --> Native
```

## Current evidence

Native Windows x64 build and real RTX 4070 CUDA ABI probe matched all 32 CPU results; six Blood unit and four synthetic native lifecycle tests passed. Actual model loading, chat, streaming, tool calls, client acceptance and performance benchmarks are **not yet qualified** for Bloodrunner. No speed claim is made from the fixture.

Start with [the prototype build instructions](apps/bloodrunner/README.md) and [the pinned baseline](packages/llama-cpp-patched/README.md). See [architecture](docs/architecture.md), [engineering setup](docs/setup-prompt.md) and the [benchmark protocol](apps/bloodrunner/docs/comparison.md).

Weights, private configuration, credentials, personal logs and generated binaries do not belong in Git. Upstream components retain their original licenses; the project-level distribution license is pending owner selection.
