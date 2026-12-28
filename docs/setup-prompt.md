# Repository setup prompt

Use the current repository and existing tools, not a fresh unrelated scaffold. Follow AGENTS.md, exact source pins, current local ADRs, and permission boundaries.

- Architecture Compass: for this fresh repository use setup / complete. Evaluate every currently applicable adoptable decision and record adopted, adapted, deferred (with concrete trigger) or rejected with rationale. Reconcile existing local ADRs rather than renumbering or replacing them. Use the actual installed skill's catalog and report evidence; do not imply this initial prompt itself is a completed full-coverage setup.
- Code Quality: use Blood's pinned compiler, typecheck, unit tests and native fixtures for native source; use shared JS/TS Code Quality setup only once maintained JS/TS exists. Use doctor/repair for existing configuration instead of reinstalling. No speculative dependency upgrades.
- Greppy/workspace search, test profile and any other applicable skill: check installed/authorized capabilities with doctor and reuse the existing workspace. No configuration or services without authority.
- CI: follow the Compass CI patterns. Separate changed-contract lanes; parallelize independent tasks, use pinned toolchain and verified dependency/build caches, cancel stale PR runs, preserve all required checks. Keep GPU-only qualification manual/explicit; no paid runners, deployment, provider requests, release or workflow changes without applicable permission.
- Prefer the lightest website stack that meets requirements; static HTML first, Solid 2 + Tailwind if actual interaction justifies it. Do not add a package manager or web dependencies to native components merely for consistency.
- Deliver a scoped PR and exact validation receipt. Distinguish source implementation, build, synthetic correctness, native real-model acceptance, measured optimization, and release. Preserve the running engine and local files. No user Codex model session or token use.
