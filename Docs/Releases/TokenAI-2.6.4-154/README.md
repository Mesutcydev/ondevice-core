# TokenAI 2.6.4 (154) — LFM3 DFlash2 speculative decoding & drafter downloads

TestFlight build `154` for version `2.6.4` (`VALID`), with `en-US` TestFlight "What to Test" notes updated. Source commit: `061e074cea5bbe98ebe51e7c2c99045ebfb0a9fe`.

Not attached to App Store version `2.6.4` or submitted for App Review.

## What changed on top of 153

- **LFM3 DFlash2 audit & licensing**: Added `Docs/LFM3_DFLASH2_AUDIT.md`, LFM Open License v1.0 copies for `LiquidAI/LFM3-1.7B-DFlash2-GGUF` and `LiquidAI/LFM3-VL-2B-DFlash2-GGUF`, pinned revisions in `AuditedModelRevisions.json`, and updated `THIRD_PARTY_NOTICES.md`, `LegalDocuments.swift`, and `Docs/LFM3_SUPPORT.md`. No code or assets were copied from `Liquid4All/lfm3-metal`.
- **Native runtime (`llama.cpp` b13145)**: Extended `tokai-spec-shim.{h,mm}` and `Patches/llama.cpp-b13145-tokai-spec-shim.patch` with `TOKAI_SPEC_KIND_DFLASH2`, `pos_max`, `clear`, `process_embd`, `draft_dflash2`, `sampler_*`, and `verify` (keeping dormant MTP disabled via `k_tokai_mtp_enabled = false`). Rebuilt `build/Qwen4PrismNative/llama.xcframework` with all 17 `tokai_spec_*` symbols exported.
- **Download Library entries**: Added `LFM3 1.7B DFlash2 Drafter` (`d061c25fbbc1c516a1e0ff077e0195bf860d2277`, `231,948,000` B) and `LFM3 VL 2B DFlash2 Drafter` (`029d22bdaef815fd6ec44e9a6b01521b947a1729`, `231,948,064` B) under `category: .utility` (`Models → Discover → Tools`), stored under `Documents/Drafters/`. Updated `ODModelDetailView.swift`, `ODBridge.swift`, and `ContentView.swift` so tapping a drafter routes to its companion-drafter guidance toast rather than Core AI Packs.
- **DFlash2 bridge & policy wiring**: Added `GGUFPerformanceTuning.speculativeDFlash2` (LFM3 non-Omni target on GPU, drafter present, nominal/fair thermal, no Low Power Mode, ≥700 MB spare memory) and wired `n_rs_seq=16` exact recurrent-state rollback plus DFlash2 text, continuation, multimodal, and Lens loops in `LlamaCppBridge.swift`, `LlamaCppVLMService.swift`, `CodingAssistantService.swift`, and `MiniCPMV47VisionBackend.swift`.
- **Tests & standalone contract fix**: Added DFlash2 unit tests in `IOSLocalLLMTests/LFM3CatalogTests.swift` and fixed pre-existing `Qwen4Catalog` / `MiniCPM5Catalog` extraction drift in `scripts/tests/extract_minicpm_context_contracts.py`.

## Verification

- `./scripts/build_qwen4_runtime.sh --check` — ready; 17 `tokai_spec_*` symbols exported in `ios-arm64/llama.framework/llama`.
- `xcodebuild -workspace TokenAI.xcworkspace -scheme TokenAI -destination 'generic/platform=iOS' CODE_SIGN_ALLOWED=NO build-for-testing` — `** TEST BUILD SUCCEEDED **`.
- `python3 scripts/verify_appstore.py --source` — passed.
- `./scripts/validate_open_source.sh` — passed (1,596 keys, 14 languages; 29 brand icons; repo hygiene).
- `swift test --package-path Packages/VoiceAgentOrb` — 25/25 passed.
- `./scripts/test_minicpm_v47.sh`, `--lfm3-experimental`, `--lfm3-omni` — 91/91 passed in each mode.
- Signed export: `ONDEVICE_APPSTORE_XCODE_BUILD=27C47 ./scripts/build_appstore.sh --enable-pcc --qwen4 PUH4GMFV56` — `verify_appstore.py --app`, `verify_foundationmodels_symbols.sh` (176 symbols, 0 missing/deprecated), and `verify_appstore.py --distribution` passed.
- App Store Connect:
  - Build ID `7d69f886-33e7-48bf-98ed-8022ee8ca204`, `processingState=VALID`, `expired=false`, `usesNonExemptEncryption=false`.
  - `en-US` TestFlight "What to Test" notes updated (`betaBuildLocalizations` ID `062ec9eb-cbe1-4df1-b514-67cb8992c485`).
- Note: On-device DFlash2 throughput/runtime verification has not yet been run because no physical iPhone was connected during this session.

## Artifact

- IPA: `build/appstore/2.6.4-154/export/TokenAI.ipa` (`101,113,506` bytes)
- SHA-256: `cf4ffa77485e1715d7ca4f3afa6b0ddc54a1605ba77e4d26c14b8b35d8b2f44f`
- Source commit: `061e074cea5bbe98ebe51e7c2c99045ebfb0a9fe`
- Upload receipt: `upload-receipt.json`
- TestFlight notes: `testflight-notes-en-US.txt`
