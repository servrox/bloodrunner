# ADR-0002 — Measure before replacing

Status: Accepted.

Context: patched llama.cpp contains proven CUDA kernels, GGUF and speculative inference; rewriting indiscriminately risks correctness and performance.

Decision: first qualify native Windows model acceptance; maintain local-only lifecycle ownership and exact model/context identity. Compare equal model hashes, token sequence, sampling, output limit and settings. Replace one demonstrated bottleneck behind an explicit reversible interface only after parity and honest measurement. Keep evidence separate between CPU/synthetic/native and historical baseline.

Consequences: no benchmark claims until qualified. Explicit owner idle-window approval for timed runs, no competing GPU workload or unowned process intervention.

[Short](0002-measure-before-replacing.short.md) · [Guide](0002-measure-before-replacing.guide.md)
