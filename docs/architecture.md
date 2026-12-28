# Architecture and staged implementation

The monorepo shares decisions and evidence, not a build runtime. Keep the components independent and their toolchains pinned.

1. Reference package: a pinned sudoingX llama.cpp commit plus the verified two-file MSVC CUDA patch and pinned Qwen preset reference. Do not vendor the full upstream tree or binary/model artifacts. A clean local reproduction can be made from Git revision plus patches; report its build identity.
2. Blood app: the existing supervisor owns process, port, model identity, context readiness, deadlines, cancellation and CUDA probe. It does not duplicate the inference API, kernels, GGUF reader, tokenizer, KV cache or MTP. First qualify the real local Windows model and clients.
3. Replace one measured bottleneck at a time: investigate C ABI linkage, memory and scheduling, expert prefetch/PCIe overlap, cache balance and prefix reuse; only then consider kernel, graph, tokenizer or speculative-decoding replacements. Each change needs parity, controlled measurement and a fallback.
4. Website: static explanatory app consuming reviewed public evidence, no GPU/runtime dependency, no invented performance claims. Static HTML is sufficient initially; add islands or Solid only when actual interaction requires it.
5. Qualification: run fast CPU contract/unit tests independently of native Windows GPU tests. Separate native Windows and Linux/WSL results. Never use hosted CI as proof of RTX performance; use exact artifact/runner metadata, small local fixtures and explicit real-model gate.

Decisions: [ADR-0001](adrs/0001-separate-reference-and-rewrite.long.md), [ADR-0002](adrs/0002-measure-before-replacing.long.md), [ADR-0003](adrs/0003-separate-native-and-site-qualification.long.md).
