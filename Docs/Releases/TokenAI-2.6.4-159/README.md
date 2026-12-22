# TokenAI 2.6.4 (159) — DFlash2 regression fix & New Chat re-prewarm

TestFlight build `159` for version `2.6.4` (`VALID`), with `en-US` TestFlight "What to Test" notes updated. Source commit: `6a09fcb177dba1a1beb729a68dc7e4342f2727b2`.

Attached to App Store version `2.6.4` (`b608574b-e75c-4ad6-93aa-cb69ca79a103`) and submitted for App Review on `2026-12-22T08:41:31.619Z` (`WAITING_FOR_REVIEW`, submission ID `69049be5-2c96-44a7-82ff-78df7372fa96`). All 11 App Store locales updated (`promotionalText` and `whatsNew`).

## What changed on top of 158

- **Reverted `kernel_mul_mm_tensor16` (`Patches/llama.cpp-b13145-metal4-tensor16-fast-penalties.patch`, `scripts/build_qwen4_runtime.sh`):** Build `158` iPhone 18 Pro Max logs showed `tensor16` regressed `draft` (`6.8 → 11.0 ms/step`) and `verify` (`~13 → 26.4 ms/step`, `75–128 tok/s`). Restored all 6 `ggml-metal` files to `ee33ff4` so `ne11 = 4..16` returns to `mul_mv_mma`, while keeping ONLY `src/llama-sampler.cpp` (`O(|token_count|)` direct-indexed penalties fast path, `sample = 0.1–0.3 ms/step`) and `tokai_spec_has_metal4_tensor()` diagnostic helper.
- **Returned iOS DFlash2 width to `7` (`LlamaCppBridge.swift`):** `defaultDFlash2DraftMax` returns `7` on iOS (`n_rs_seq = 8`, `rt = 1` `mul_mv_mma`; `15` on Mac Catalyst), keeping `metal4Tensor=` in the breadcrumb and `llama_synchronize(c)` inside `verifySec`.
- **Re-prewarm on New Chat (`CodingAssistantView.swift`):** Calls `assistant.refreshGGUFSystemPrewarmIfIdle()` at the end of `clearConversation()` so starting a new conversation while a GGUF stays loaded re-warms the system prompt after `stopGeneration()`'s KV wipe.
- **Kept from build 158:** `O(|token_count|)` penalties fast path (`sample = 0.1–0.3 ms`), separated GPU `verify=` vs CPU `sample=` timing, and `thermal: fair` idle system-prompt prewarm for `.standard` models (`37 ms` Turn-1 TTFT on `LFM3-1.7B` in build `158`).

## Verification

- Sequential `git apply` of all 6 patches against `build/qwen4-port/cache/llama.cpp-efa8709c5421c9c9303aeab8e3a30efa5534c118.tar.gz` — `OK` on all 6.
- `./scripts/build_qwen4_runtime.sh` (ios-sim, ios-device, Mac Catalyst) and `--check` — passed.
- `xcodebuild -workspace TokenAI.xcworkspace -scheme TokenAI -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build-for-testing` — `** TEST BUILD SUCCEEDED **`.
- `python3 scripts/verify_appstore.py --source` — passed.
- `./scripts/validate_open_source.sh` — passed (1,596 keys, 14 languages; 29 brand icons; repo hygiene).
- `swift test --package-path Packages/VoiceAgentOrb` — passed.
- `./scripts/test_minicpm_v47.sh`, `--lfm3-experimental`, `--lfm3-omni` — 91/91 passed in each mode.
- Signed export: `ONDEVICE_APPSTORE_XCODE_BUILD=27C47 ./scripts/build_appstore.sh --enable-pcc --qwen4 PUH4GMFV56` — `verify_appstore.py --app`, `verify_foundationmodels_symbols.sh` (176 symbols, 0 missing/deprecated), and `verify_appstore.py --distribution` passed.
- App Store Connect:
  - Build ID `d33a8283-c872-41c1-8724-a3df43b79453`, `processingState=VALID`, `expired=false`, `usesNonExemptEncryption=false`, attached to version `2.6.4` (`b608574b-e75c-4ad6-93aa-cb69ca79a103`).
  - `en-US` TestFlight "What to Test" notes updated (`betaBuildLocalizations` ID `5d52209b-750a-454b-aa90-66bd870a6de4`).
  - Updated and verified `promotionalText` + `whatsNew` across all 11 App Store locales (`ar-SA`, `de-DE`, `el`, `en-US`, `es-ES`, `hi`, `ja`, `pt-PT`, `ro`, `ru`, `tr`) and updated App Review notes (`c92f7d61-9e63-454d-befc-bd432941b486`).
  - `asc validate` passed (`0` errors, `0` blocking, `1` non-blocking warning for `APP_IPHONE_DUO` not being in `asc`'s catalog).
  - Submitted for App Review: submission ID `69049be5-2c96-44a7-82ff-78df7372fa96`, `state=WAITING_FOR_REVIEW`, `submittedDate=2026-12-22T08:41:31.619Z`.

## Artifact

- IPA: `build/appstore/2.6.4-159/export/TokenAI.ipa` (`101,132,820` bytes)
- SHA-256: `ab50a0cad80a3db2e9daba37b66f56ec3438a6e0e1614f643bcab85a043d9e96`
- Source commit: `6a09fcb177dba1a1beb729a68dc7e4342f2727b2`
- Upload receipt: `upload-receipt.json`
- App Store metadata snapshot: `appstore-metadata-2.6.4.json`
- App Store submission receipt: `appstore-submission-receipt.json`
- TestFlight notes: `testflight-notes-en-US.txt`
