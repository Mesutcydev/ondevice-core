# TokenAI 2.6.5 (163) — Qwen4-35B-A3B Speed & First-Answer Latency

App Store release build `163` for version `2.6.5` (`VALID`), submitted for App Review on `2026-12-26T15:42:22.441Z` (`WAITING_FOR_REVIEW`, submission ID `3383db0b-4d67-48a0-af92-b1fe50ecc687`). Source commit: `9f969a9`.

## What changed on top of 2.6.5 (162)

- **Qwen4-35B-A3B Decode Optimizations:** Switched default DFlash2 drafter to compact `Q4_K_M` (`maternion/Qwen4-35B-A3B-DFlash2-GGUF`, `draft_n_max = 7`), upgraded Apple UMA zero-blit MoE expert streaming to 16 threads with a 32 MiB host-side hot-row CLOCK LRU PLE cache (`F_NOCACHE` parallel `pread`), integrated upstream `llama.cpp` Metal kernels, and tuned jetsam-safe 12 GB MoE cache sizing with a 512 MiB DFlash2 reserve (~22–23 tok/s on iPhone 18 Pro Max).
- **First-Answer Latency (TTFT):** Emit token 0 before final-chunk `tokai_spec_process`, run hybrid prewarm in a single sweep, preserve partial prewarm on cancel, and skip single-batch mid-prefill checkpoints.
- **UI Fix:** Fixed `ODBridge.modelBadges` ordering so `LFM3 VL 2B` renders `["DFlash2", "Vision"]`.

## Verification

- `python3 scripts/verify_appstore.py --source` — passed.
- `./scripts/validate_open_source.sh` — passed (1,733 keys, 14 languages, 29 icons, hygiene).
- `./scripts/build_qwen4_runtime.sh --check` — passed.
- Device tests on `xoxo7` (from `ba85730`): 74/74 passed, 0 failures (`Qwen4SupportTests`, `LFM3CatalogTests`, `ModelStoragePathsTests`, `HFDownloadScopeTests`).
- Archive & export (`Xcode 27.3 / 27C47`, `--enable-pcc --qwen4`, manual distribution export via `ExportOptions-manual.plist`):
  - `verify_appstore.py --app` — passed.
  - `verify_foundationmodels_symbols.sh` — passed (176 symbols, 0 missing/deprecated).
  - `verify_appstore.py --distribution` — passed (`PUH4GMFV56`, `2.6.5 (163)`, `27C47`).
- Signed entitlements verified inside exported `TokenAI.app`:
  - `com.apple.developer.declared-age-range = true`
  - `com.apple.developer.sensitivecontentanalysis.client = ['analysis']`
  - `com.apple.developer.private-cloud-compute = true`
  - `com.apple.developer.kernel.extended-virtual-addressing = true`
  - `com.apple.developer.kernel.increased-memory-limit = true`
  - `com.apple.security.application-groups = ['group.com.token.TokenAI']`
- App Store Connect:
  - Build ID: `3ee1585b-c50b-4078-b15c-8c9bdf1b5073`, `processingState = VALID`, `expired = false`, `usesNonExemptEncryption = false`, attached to version `2.6.5` (`ded0bc91-57b5-438d-b0f5-147d3e279cf3`).
  - `asc validate` — passed (`0` errors, `0` blocking, `1` non-blocking warning for `APP_IPHONE_DUO` screenshot display type).
  - `asc review doctor` — passed (`blockingCount = 0`).
  - Submission ID: `3383db0b-4d67-48a0-af92-b1fe50ecc687` (`WAITING_FOR_REVIEW`, `submittedDate = 2026-12-26T15:42:22.441Z`).

## Artifact

- IPA: `build/appstore/2.6.5-163/export/TokenAI.ipa` (`101,694,706` bytes)
- SHA-256: `d428e707102907d00c06284cfaaa2630c7824d2a7385dac3ba68ecc744ec1288`
- Upload receipt: `build/appstore/2.6.5-163/upload-receipt.json`
- Submission receipt: `build/appstore/2.6.5-163/appstore-submission-receipt.json`
