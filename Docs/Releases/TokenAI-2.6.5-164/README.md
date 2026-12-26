# TokenAI 2.6.5 (164) — Pack of Pups 12 GB Jetsam Fix & Prefill MoE Cache Seeding

App Store release build `164` for version `2.6.5` (`VALID`), replacing cancelled build `163` (`3383db0b-4d67-48a0-af92-b1fe50ecc687`). Submitted for App Review on `2026-12-26T17:23:15.788Z` (`WAITING_FOR_REVIEW`, submission ID `2b4a9a08-a7bd-4aa8-a7a9-6f6d546b5266`). Source commit: `e4b387c`.

## What changed on top of 2.6.5 (163)

- **Pack of Pups / Qwen4 12 GB Jetsam Fix (`CodingAssistantService.swift`, `LlamaCppBridge.swift`):**
  - Reproduced the real-app crash on `iPhone19,3` (`xoxo7`): `kvGrowthBudget` doubled `n_ctx` from `8,192` → `16,384` alongside `moeCacheMB = 2,496` and DFlash2 (`n_rs_seq = 8`), triggering daemon kills during prewarm and a hard jetsam kill on Turn 1.
  - Deducted `estimatedHybridMetalTrunkBytes + 900 MB` (`hybridKVGrowthRuntimeReserveBytes`) and `640 MiB` (`dflash2MemoryReserveBytes`) from `kvGrowthBudget` so 12 GB iPhones stay at `8,192` context with DFlash2 (while 24–32 GB+ Macs can still grow to 16K).
  - Updated `moeCacheBytes` to a `3/4` envelope (was `7/8`), `640 MiB` DFlash2 reserve, and 12 GB caps of `2,048 MiB` with DFlash2 / `3,072 MiB` plain.
  - Added a live post-target headroom guard (`draftFileBytes + 450 MB`) in `attachDFlash2IfEligible` before calling `tokai_spec_init`.
- **Prefill MoE Cache Seeding (`Patches/llama.cpp-b13145-qwen4-perf.patch`):**
  - Ported `seed_from_prefill` into `llama-moe-cache.h`, `llama-moe-cache.cpp`, and `llama-context.cpp` (with zero-blit `ggml_backend_synchronize` before `ids` readback) so cold large-batch prefill seeds empty UMA MoE cache slots with zero extra SSD I/O.
  - Rebuilt all 3 `llama.xcframework` slices (`ios-sim`, `ios-device`, `ios-arm64-maccatalyst`).

## Verification

- **Physical `xoxo7` (`iPhone19,3`, 12.15 GB RAM):**
  - Unit tests: `Qwen4SupportTests` 41/41 (+3 skipped), `IOSLocalLLMTests` 69/69 (+3 skipped), `HFDownloadScopeTests` 7/7 — **0 failures**.
  - **LFM3-1.7B + DFlash2:** **`248.38 tok/s`** (88 tokens, `avg=6.29`, `draft=6.1 ms`, `verify=0.4 ms`, `sample=14.6 ms`, `inject=0.2 ms`) — zero regression.
  - **Real-app stress test (`LFM3 → unload → Pack-of-Pups`, `growth=auto`, `ctx=8192`):** passed cleanly (`actualCtx=8192`, `actualCacheMB=2048`, `usesGPU=true`, `dflash2=true`, `after_turn2 footprint=2,678.7 MB`, `avail=3,977.3 MB`, `t1=17.55 tok/s`, `t2=20.52 tok/s`).
  - **Cold-start `seed_from_prefill` benchmark (`TOKAI_MOE_CACHE_MB=2048`, `dflash2=ON`):** `llama_moe_cache: seeded 1716 slots from prefill`, `4,626` large-batch cache copies (`1,517.91 MiB`), **first cold turn `23.24 tok/s`** (`avg=7.11`), steady **`20.55 tok/s`** (`67.23%` decode hit rate).
- **Source & Hygiene:** `verify_appstore.py --source`, `validate_open_source.sh` (1,733 keys, 14 languages, 29 icons), and `build_qwen4_runtime.sh --check` passed.
- **Archive & Export (`Xcode 27.3 / 27C47`, `--enable-pcc --qwen4`, `ExportOptions-manual.plist`):**
  - `verify_appstore.py --app`, `verify_foundationmodels_symbols.sh` (176 symbols, 0 missing/deprecated), and `verify_appstore.py --distribution` passed (`PUH4GMFV56`, `2.6.5 (164)`, `27C47`).
  - Signed entitlements verified: `declared-age-range = true`, `sensitivecontentanalysis.client = ['analysis']`, `private-cloud-compute = true`, `extended-virtual-addressing = true`, `increased-memory-limit = true`, `application-groups = ['group.com.token.TokenAI']`.
- **App Store Connect:**
  - Build ID: `6585608d-0a99-402b-bb11-73d86d8c64a9` (`VALID`, `expired = false`, `usesNonExemptEncryption = false`), attached to `2.6.5` (`ded0bc91-57b5-438d-b0f5-147d3e279cf3`).
  - `asc validate` (`0` errors, `0` blocking, `1` non-blocking warning for `APP_IPHONE_DUO`) and `asc review doctor` (`blockingCount = 0`) passed.
  - Submission ID: `2b4a9a08-a7bd-4aa8-a7a9-6f6d546b5266` (`WAITING_FOR_REVIEW`, `submittedDate = 2026-12-26T17:23:15.788Z`).

## Artifact

- IPA: `build/appstore/2.6.5-164/export/TokenAI.ipa` (`101,716,666` bytes)
- SHA-256: `f88bfec3517c7a1c93f1656d3e0922d6eb54404cdb3ccfc574554ffd1301d3b7`
- Upload receipt: `build/appstore/2.6.5-164/upload-receipt.json`
- Submission receipt: `build/appstore/2.6.5-164/appstore-submission-receipt.json`
