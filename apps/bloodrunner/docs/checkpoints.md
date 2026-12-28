# Checkpoints — 2026-12-28

## 1. Native executable and CUDA ABI

- Blood 0.0.25 installed Linux compiler emitted native Windows x64 PE using existing
  unwrapped Clang 21.1.8/lld and MSVC 14.44.35207 + SDK 10.0.26100.0 libraries.
- Verified official native Windows Blood 0.0.25 archive before extracting; its version
  command ran (no installation or PATH changes). The cross-compiled Blood executable itself
  ran natively. Initial hello SHA-256 57e5f4dc5c6f4fdd11007116fa89ece5b75d8e146c42049de9fa884dfd763049.
- Initial native CUDA probe SHA-256 7f9afce628d240990d48113a5c34eced3e200999a57b1c945a834513bfc9d30e.
  Driver-reported capability 8.9; a 32-thread CUDA PTX kernel produced exactly
  the CPU expected 32 values. Driver context and allocations were released.

## 2. Pinned backend and safe ownership

- Existing engine HEAD 8326b562193de2755c46e908ac4809fec089aa58 and preset HEAD
  649abf0c5b60149034f8558efc8561bd0c250afc. Executable
  SHA-256 5bae72f3d17980b7ff81c7eaa166c20b0cf627b358363987f178def91229b70d.
  Both provided MSVC constexpr fixes were confirmed by targeted line-ending-insensitive diff.
  Full source status is not claimed clean (Windows line-ending noise).
- Original shards verified in order:
  40c7bdd2fd62becb73f69e1a2b921892047deff976376091ceba6419f8064e01
  and 419b93856e79a6f2338160d98d3b6b75042c57786af92c3010405b7b808dc4b4.
- Implemented Blood-owned child process group/Job, direct argv and restricted inherited
  environment, exclusive free loopback reservation, child readiness marker + API model/context,
  start/stop/cancel deadline, managed-process-only cleanup. Native synthetic tests passed
  start/stop, restart, startup failure and pre-ready cancellation; each verified port and PID
  release, with spaced executable and model paths. No inference claim.

## 3. Exact current runnable artifacts

- Windows Bloodrunner SHA-256:
  6750a35417d52906f9e3f11839a9797c462ae559b2653fa408765ca5958dcb56
- Windows fixture SHA-256:
  4a73bdca311727e4045d89eaaa6c8dea9943df0af27eeaffa72d29e3962bb92b
- Linux x64 Bloodrunner SHA-256:
  85e85c8c51018c8a70dd3cf69b2be7eee0da4ed0df4bd9660335c724b24838cb
- Blood check/lint: pass, zero findings. Six unit tests passed. Reproducible Windows
  build script ran; current candidate revalidated natively: CUDA_OK SM=8.9 WORDS=32
  CPU_MATCH=true; all four native synthetic lifecycle cases pass on ports 58118,
  58126, 58135 and 58136. All owned children and listeners released.
- Linux x64 compilation succeeded; WSL driver load via installed driver library directory
  returned CUDA result 304. Separate environment, no WSL GPU success claim.
- Native actual model launch preflight was refused at 6,313 MiB available VRAM versus
  the established 8,500 MiB safe floor. No actual model process started, no existing engine
  stopped, no real chat/stream/tools or Pi/Hermes inference run yet. The user-supplied
  prior performance baseline remains historical only.
- Production preset, functional smoke and isolated client tests are ready. Client URL guard
  passed six assertions. No timed benchmark, external provider, publication or deployment.

**Next executable gate:** once at least 8,500 MiB is genuinely free with no competing
engine, run the real native 262144-context functional smoke via the guarded start script.
Verify chat, SSE, tool arguments, release, repeat and use the isolated Pi/Hermes clients
separately. After this, obtain explicit permission for a timed comparison window of at
most ten minutes. Do not claim or optimize performance from the fixture.
