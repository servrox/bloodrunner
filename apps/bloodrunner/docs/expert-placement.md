# Expert placement across prefill and decode

## First experiment on a 12 GB RTX 4070

Test whether keeping more layers in the persistent cache reduces expert uploads when decoding resumes after a large prefill. Keep the existing RAM and VRAM budgets. This is a hypothesis for the [pinned MIT fork](https://github.com/sudoingX/llama.cpp/blob/8326b562193de2755c46e908ac4809fec089aa58/LICENSE).

The fork [moves the last eligible layers](https://github.com/sudoingX/llama.cpp/blob/8326b562193de2755c46e908ac4809fec089aa58/src/llama-moe-cache.cpp#L2676-L2714) into spare compute memory. [Large microbatches](https://github.com/sudoingX/llama.cpp/blob/8326b562193de2755c46e908ac4809fec089aa58/src/llama-moe-cache.cpp#L2416-L2428) can read persistent entries but overwrite borrowed banks. When the banks return, [the fork clears their slots and retains usage statistics](https://github.com/sudoingX/llama.cpp/blob/8326b562193de2755c46e908ac4809fec089aa58/src/llama-moe-cache.cpp#L2814-L2865). The clearest test therefore includes a warm decode, another large prefill and a second decode in the same process.

[Borrowed capacity](https://github.com/sudoingX/llama.cpp/blob/8326b562193de2755c46e908ac4809fec089aa58/src/llama-moe-cache.cpp#L2681-L2695) is the smaller of the slots that fit and the number of experts across the moved layers. Apply the same limit during planning and allocation. If the candidate loses slots, report the capacity change separately. Even with equal slots, more layers now compete for persistent space. Check whether sustained decode slows after the initial savings.

## Lessons from comparable implementations

- **Mixtral offloading** assigns [one eviction group per layer](https://github.com/dvmazur/mixtral-offloading/blob/ce545188b804238f0b23a59fc45e6a8f8b390c40/src/build_model.py#L220-L233) and [evicts the least recently used expert](https://github.com/dvmazur/mixtral-offloading/blob/ce545188b804238f0b23a59fc45e6a8f8b390c40/src/expert_cache.py#L23-L50). It can [serve resident experts first while queuing a bounded number of transfers](https://github.com/dvmazur/mixtral-offloading/blob/ce545188b804238f0b23a59fc45e6a8f8b390c40/src/expert_cache.py#L135-L189). If persistent misses rise, inspect which layers lose residency before testing a per-layer allowance. Evaluate transfer overlap separately with a GPU trace.
- **MoE-Infinity** tracks [prefill and decode counts separately per request](https://arxiv.org/html/2401.14361v3#S4.SS3) and [prioritizes early layers](https://arxiv.org/html/2401.14361v3#S4.SS6) because later layers offer more time to prefetch. Compare the first decode steps with steady state before adding any predictor. The [phase policy](https://github.com/EfficientMoE/MoE-Infinity/blob/b2090f1d5b172201cb1353973d31ba597e672496/core/prefetch/expert_policy.h#L23-L37) has separate admission settings and access counters. Its [offline simulator](https://github.com/EfficientMoE/MoE-Infinity/blob/b2090f1d5b172201cb1353973d31ba597e672496/benchmarks/cache_simulator/README.md#L1-L24) compares eviction policies on the same recorded routes. A replay could screen alternatives cheaply. Final timing still needs the real graph.
- **KTransformers** [ranks individual experts across all layers](https://github.com/kvcache-ai/ktransformers/blob/3b0ae721551a8077283c2904bf922e59309f99d9/kt-kernel/python/experts_base.py#L439-L490) using activation counts and a fixed GPU budget. Its [placement options](https://github.com/kvcache-ai/ktransformers/blob/3b0ae721551a8077283c2904bf922e59309f99d9/doc/en/kt-kernel/experts-sched-Tutorial.md#L98-L132) provide useful controls. Compare frequency ranking with a uniform allocation on different prompts from those used to collect the counts. Our group totals alone cannot identify individual hot experts.

These are design references only. The inspected [Mixtral revision uses MIT](https://github.com/dvmazur/mixtral-offloading/blob/ce545188b804238f0b23a59fc45e6a8f8b390c40/LICENSE) and [MoE-Infinity revision uses Apache-2.0](https://github.com/EfficientMoE/MoE-Infinity/blob/b2090f1d5b172201cb1353973d31ba597e672496/LICENSE). The [KTransformers revision uses Apache-2.0](https://github.com/kvcache-ai/ktransformers/blob/3b0ae721551a8077283c2904bf922e59309f99d9/LICENSE). No code from these three projects is bundled.

## Bloodrunner trial

The paired run at `4447401` on January 2, 2027 used 2,048 input tokens, 128 generated tokens, a 32,768-token window, draft 3 and a 2,496 MiB cache. Across both launch orders the adaptive single pass changed decode by +0.32%, with opposite signs in the two orders. The schedule changed on 952 of 4,000 recorded layer calls per trial. Each arm still recorded 3,437 uploads. Those counters include warmup and exclude the last unreported interval.

In each of the two observed warm intervals per launch, the 28 persistent layers needed zero uploads. The 12 borrowed layers needed 637 uploads each interval. This is a repeated synthetic prompt, so cross-request reuse may be unusually high.

The [Blood placement experiment](../../../packages/expert-schedule/README.md#preserve-experts-across-prefill) changes the number of layers assigned to each group while keeping the original eviction logic, both passes and all slots. It borrows the idea of grouping by layer from Mixtral and uses the prefill boundary to distinguish reusable weights from overwritten ones. It introduces no external dependency.

## Measurement caveat

The pinned engine already has an expert trace. [Enabling it disables in-graph lookups](https://github.com/sudoingX/llama.cpp/blob/8326b562193de2755c46e908ac4809fec089aa58/src/llama-moe-cache.cpp#L1385-L1397). Use a separate diagnostic run for routing data and keep tracing off in timed comparisons. Replaying a trace measures cache behavior only. An offline estimate must account for temporary storage being reused at prefill.

## Evidence to collect

Alternate baseline and candidate order with identical prompts, model, decoding settings and cache budget. Compare output token hashes, prompt time, decode throughput and peak host and device memory. Record [layer and slot counts, bank fills, misses and uploaded MiB](https://github.com/sudoingX/llama.cpp/blob/8326b562193de2755c46e908ac4809fec089aa58/src/llama-moe-cache.cpp#L2971-L2991). A fill counts bank initialization. The counters split microbatches at eight tokens, so use separate phase timings to attribute a change to decode.

## Results and next experiment

In the January 2, 2027 trial at `df76658`, keeping 34 layers persistent increased recorded uploads from 3,437 to 3,652. Decode rose 0.88% in the direct-first run, inside the 1.59% sample spread. WSL started during the opposite order, so that comparison is excluded. Keeping 37 layers persistent produced 4,118 uploads and a 1.68% paired decode loss. All 24 measured output digests matched. Each server used 1,535 persistent and 632 borrowed slots.

The [local frequency experiment](../../../packages/expert-schedule/README.md#local-frequency-profiles) keeps the reference layer split. It tests whether choosing individual experts for the persistent slots can reduce transfers on unseen chat and coding prompts. All three upstream designs inform the experiment. The only reused simulator code comes from the pinned llama.cpp revision.
