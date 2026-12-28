# ADR-0003 — Separate native and site qualification

Status: Accepted.

Decision: preserve pinned native compiler and deterministic CPU fixtures; qualification of actual GPU requires explicitly designated hardware. Validate source and CI changes by owning boundary. Use independent parallel lanes and verified caches; do not treat successful synthetic or skipped jobs as full acceptance. Site starts static and must not import inference implementation or cause GPU work. Add JS/TS only with demonstrated interaction needs and scoped quality checks. No automated deploys or paid runners as part of bootstrap.

Consequences: faster reliable CI, no fabricated native performance proof, site can evolve independently. Revisit site stack when interactive requirements exist.

[Short](0003-separate-native-and-site-qualification.short.md) · [Guide](0003-separate-native-and-site-qualification.guide.md)
