# Reuse and provenance

The first Bloodrunner milestone is a Blood-owned process supervisor around the known patched
llama-server, not an independent inference implementation or a performance claim.

| Reuse | Pin / license | Current decision |
| --- | --- | --- |
| [sudoingX/llama.cpp](https://github.com/sudoingX/llama.cpp/tree/8326b562193de2755c46e908ac4809fec089aa58) | 8326b562193de2755c46e908ac4809fec089aa58; MIT, exact fork license verified | Reuse existing locally built executable, its existing CUDA kernels, GGUF, tokenizer, KV cache, MoE and MTP. No fork source copied or changed in this milestone. |
| [sudoingX/qwen4-35b-mtp](https://github.com/sudoingX/qwen4-35b-mtp/tree/649abf0c5b60149034f8558efc8561bd0c250afc) | 649abf0c5b60149034f8558efc8561bd0c250afc; Apache-2.0, exact license verified; root NOTICE absent | Adapt the user-supplied native preset reference and adaptive cache calculation. The tuning is isolated to the Windows operator script. The original source, MSVC patches, local binaries and weights remain untouched. |
| [Blood](https://github.com/anomalyco/blood/releases/tag/v0.0.25) | v0.0.25 / 427981f4d5a53da52eaa1f70b75170bd23c2de46; MIT | Use the installed compiler, native process ownership, sockets, clock, JSON and standard library. The official Windows release archive SHA-256 is 5a1b0c39c73243f5371d05e60f9f9880255f1d8e3b5069a86c4c77f4bf81b914. |
| [Heman10x-NGU/llama.blood](https://github.com/Heman10x-NGU/llama.blood/tree/929f05a388a817a71a9b8b8ece750d8127315a10) | 929f05a388a817a71a9b8b8ece750d8127315a10; MIT, license verified | Read its CUDA driver bridge. It is POSIX-specific and the pinned model architecture differs. Use its dynamic driver API and primary context pattern as reference only; original C code was not copied. The 32-element smoke kernel is original and isolates the language/ABI/driver boundary. |
| [Traves-Theberge/llama.blood](https://github.com/Traves-Theberge/llama.blood/tree/006ea2e017a6eeb45e277791d14a5c522ef47c84) | 006ea2e017a6eeb45e277791d14a5c522ef47c84; license/source to verify before adoption | Candidate for incremental GGUF parser parity, not adopted until an actual bottleneck is measured. |
| [jayleaton/qwen4-blood-spark](https://github.com/jayleaton/qwen4-blood-spark/tree/acbdb6cc25e3746411cbaaaa258e28932fcc079f) | acbdb6cc25e3746411cbaaaa258e28932fcc079f; license/source to verify | Candidate for later Qwen/MTP work; SM121a/EXL3 differs from SM89/GGUF. No speculative port. |
| [marrow](https://github.com/codepawl/marrow/tree/217b21be93fe7752e5d0f2f14293d56e9c1679e0) and [atomic-engine](https://github.com/AtomicBot-ai/atomic-engine/tree/7927c244c094e8220600f78cf256d6c2123bd852) | pinned candidate revisions; license/source to verify | Later allocation/expert-placement comparisons. No new allocator or graph engine without a measured gap. |

The supervisor delegates the existing OpenAI-compatible API directly to the owned llama-server.
It does not proxy requests or introduce another serving framework; curl is only a bounded loopback
readiness client. The synthetic fixture is test-only. Existing user applications and endpoint
ports are not modified.

The Windows preset script adapts the upstream Apache-2.0 kernel environment and argument configuration for this local supervisor; paths are parameters, not copied machine paths. The original license is retained under docs/licenses/. No Bloodrunner project publication license has been assigned by this checkpoint.
