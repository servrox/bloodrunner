# ADR-0001 — Separate reference and rewrite

Status: Accepted for initial project layout.

Context: native reference exists, full rewrite is not qualified.

Decision: maintain exact upstream source identity and a deterministic narrow patchset under packages/llama-cpp-patched, preserve original upstream licenses; no source tree duplication, model weights, binary artifacts, user paths or configs. Keep apps/bloodrunner source and apps/site explanation independent. Version new baseline changes in reviewed PRs; do not silently update the reference.

Consequences: compact history, reproducible clean baseline and independent validation. Upstream availability is a build prerequisite; later evaluate a maintained upstream fork if patch divergence grows.

[Short](0001-separate-reference-and-rewrite.short.md) · [Guide](0001-separate-reference-and-rewrite.guide.md)
