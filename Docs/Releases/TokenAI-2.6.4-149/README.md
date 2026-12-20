# TokenAI 2.6.4 (149) — Pack of Pups, Qwen 4 reasoning-effort template & GGUF startup warmup

App Store version `2.6.4` (`b608574b-e75c-4ad6-93aa-cb69ca79a103`, `PREPARE_FOR_SUBMISSION`) with build `149` attached and all 11 App Store locales updated (`whatsNew` + `promotionalText`) plus all 15 TestFlight locales updated ("What to Test"). Source commit: `46f18389aa48f7036e2b8ddf27b667f4ed11502d`.

## What changed on top of 148

- **Pack of Pups preset (`pack-of-pups-q2k-gguf`)**: LoyalAI's ternary Qwen4-35B-A3B fine-tune (`Hugme06/Pack-of-Pups-GGUF` @ `364d0f8a`, 18.6 GB in 4 shards + `LICENSE`, Apache-2.0) with un-rotated Q2_K routed experts, Q8_0 Metal trunk (~3.7 GB), and 4.5 GB ternary (`PTQ1_0`) lazy n-gram table for 12 GB+ iPhones and Apple silicon Macs.
- **Qwen 4 / Pack of Pups official reasoning-effort prompt turn**: `ChatTemplate.qwen4` emits `"Reasoning effort is set to high/off."` so disabling Thinking reliably suppresses reasoning, and `systemPromptPrefixParts` aligns GGUF prewarm byte-for-byte with Turn 1.
- **Faster GGUF startup & thinking-aware prewarm**: background `LlamaCppVLM.warmUpBackend()` compiles Metal shaders at launch when an installed GGUF assistant is selected; `armPrewarm()` eliminates the late-start cancel race; prewarm runs at `.userInitiated` priority and re-warms when the composer Thinking switch flips; added `GGUF prewarm skipped` and `GGUF prefix miss` diagnostics.

## Verification

- `./scripts/validate_open_source.sh` (1,596 keys, 14 languages; 29 brand icons) — passed.
- `python3 scripts/verify_appstore.py --source` — passed (including `Hugme06/Pack-of-Pups-GGUF` revision check).
- `./scripts/build_qwen4_runtime.sh --check` — passed.
- `swift test --package-path Packages/VoiceAgentOrb` — 25/25 passed.
- `xcodebuild build-for-testing` (generic iOS) — `TEST BUILD SUCCEEDED`.
- `QA/NativeUI` (`NativeUIReview`, generic iOS Simulator) — `BUILD SUCCEEDED`.
- Signed export: `ONDEVICE_APPSTORE_XCODE_BUILD=27C47 ./scripts/build_appstore.sh --enable-pcc --qwen4 PUH4GMFV56` — `verify_appstore.py --distribution` & `verify_foundationmodels_symbols.sh` passed.
- App Store Connect:
  - Build ID `127ad595-2249-43a0-87f9-174dc647fbad`, `processingState=VALID`, `internalBuildState=IN_BETA_TESTING`, `externalBuildState=READY_FOR_BETA_SUBMISSION`.
  - App Store version `2.6.4` (`b608574b-e75c-4ad6-93aa-cb69ca79a103`, `PREPARE_FOR_SUBMISSION`) created with build `149` attached.
  - Read-back verified exact `whatsNew` + `promotionalText` across all 11/11 App Store locales (`ar-SA`, `de-DE`, `el`, `en-US`, `es-ES`, `hi`, `ja`, `pt-PT`, `ro`, `ru`, `tr`).
  - Read-back verified exact "What to Test" notes across all 15/15 TestFlight locales.

## Artifact

- IPA: `build/appstore/2.6.4-149/export/TokenAI.ipa` (`98,654,311` bytes)
- SHA-256: `f12dafd0a882c2eeac53be5f30943c04387bdea4fd560a9e96ecc5dd09e9ab76`
- Source commit: `46f18389aa48f7036e2b8ddf27b667f4ed11502d`
- Upload receipt: `upload-receipt.json`
- App Store metadata: `AppStoreMetadata/TokenAI-2.6.4/` (11 locales)
