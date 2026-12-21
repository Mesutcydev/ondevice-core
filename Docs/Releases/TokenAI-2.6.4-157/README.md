# TokenAI 2.6.4 (157) — GGUF/LFM3 TTFT tuning

TestFlight build `157` for version `2.6.4` (`VALID`), with `en-US` TestFlight "What to Test" notes updated. Source commit: `71c82f02e7c488c34f232e1b046804ef6f2de8c0`.

Not attached to App Store version `2.6.4` or submitted for App Review.

## What changed on top of 156

- **Eliminated pre-decode MainActor hop (`CodingAssistantService.swift`):** Captured `speculativeMTPEnabled` before launching `Task.detached`, removing the `await MainActor.run` stall between `GGUF generation start` and `GGUF tokenized`.
- **Reduced MainActor churn during send/stream (`ODModels.swift`, `ODBridge.swift`):** Conformed `ODCapabilities` to `Equatable`, raised periodic `diskFlagsInterval` from `2 s` to `30 s`, deferred periodic disk/metrics reads while `assistant.state == .generating`, and switched `publishSnapshot()` writes to `assignIfChanged(_:_:)`.
- **Enabled idle system-prompt prewarm for `.standard` GGUFs (`CodingAssistantService.swift`, `CodingAssistantView.swift`):** Added shared `formatGitHubPromptAddendum(_:usesLFM3NativeTools:)` and `applyingSystemPromptToolAddenda(...)` helpers so LFM3 native-tools prewarm matches Turn 1 byte-for-byte, and widened `scheduleGGUFSystemPrewarm` to `.standard` (without changing `usesStateCheckpoints`).
- **Larger dense prefill batch & single-pass tokenization (`CodingAssistantService.swift`, `LlamaCppBridge.swift`):** Raised `.standard` / `.bonsai25` `prefillBatchSize` to `512` on ≥11 GB devices (reusing the already-allocated micro-batch) and pre-allocated tokenization buffers in `tokenize(_:vocab:)` and `generateText(...)` with a resize fallback only when `written < 0`.
- **Tests (`Qwen4SupportTests.swift`, `LFM3CatalogTests.swift`):** Added assertions for `.standard` prefill batch thresholds and `test_lfm3SystemPrewarmMatchesTurn1PrefixWithNativeTools()`.

## Verification

- `xcodebuild -workspace TokenAI.xcworkspace -scheme TokenAI -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build-for-testing` — `** TEST BUILD SUCCEEDED **`.
- `python3 scripts/verify_appstore.py --source` — passed.
- `./scripts/validate_open_source.sh` — passed (1,596 keys, 14 languages; 29 brand icons; repo hygiene).
- `swift test --package-path Packages/VoiceAgentOrb` — 25/25 passed.
- `./scripts/test_minicpm_v47.sh`, `--lfm3-experimental`, `--lfm3-omni` — 91/91 passed in each mode.
- Signed export: `ONDEVICE_APPSTORE_XCODE_BUILD=27C47 ./scripts/build_appstore.sh --enable-pcc --qwen4 PUH4GMFV56` — `verify_appstore.py --app`, `verify_foundationmodels_symbols.sh` (176 symbols, 0 missing/deprecated), and `verify_appstore.py --distribution` passed.
- App Store Connect:
  - Build ID `747fb447-1eca-4869-8079-61d3c1d312c6`, `processingState=VALID`, `expired=false`, `usesNonExemptEncryption=false`.
  - `en-US` TestFlight "What to Test" notes updated (`betaBuildLocalizations` ID `24b54f65-eff7-424b-bb2a-c3b51db1fb57`).

## Artifact

- IPA: `build/appstore/2.6.4-157/export/TokenAI.ipa` (`101,130,383` bytes)
- SHA-256: `2c3bfee86924cc5703ed6a21664339809a44279317fef9b4864bb897f4e55bd8`
- Source commit: `71c82f02e7c488c34f232e1b046804ef6f2de8c0`
- Upload receipt: `upload-receipt.json`
- TestFlight notes: `testflight-notes-en-US.txt`
