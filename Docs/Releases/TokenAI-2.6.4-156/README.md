# TokenAI 2.6.4 (156) — DFlash2 Download Library badges & copy markings

TestFlight build `156` for version `2.6.4` (`VALID`), with `en-US` TestFlight "What to Test" notes updated. Source commit: `7eb5965a81444176c6fae3a12c281f66d97d8749`.

Not attached to App Store version `2.6.4` or submitted for App Review.

## What changed on top of 155

- **Orange DFlash2 badges in Download Library:** Added `bolt.fill` / `.orange` styling in `ODModelsView.swift` for `"DFlash2"` and `"DFlash2 Drafter"` pills.
- **Badge routing (`ODBridge.modelBadges`):** Marks `LFM3 1.7B` (`["DFlash2", "Thinking"]`), `LFM3 VL 2B` (`["DFlash2", "Vision"]`), `LFM3 1.7B · DFlash2 Drafter` (`["DFlash2 Drafter"]`), and `LFM3 VL 2B · DFlash2 Drafter` (`["DFlash2 Drafter", "Vision"]`). `LFM3 Omni 2B` remains unmarked (no Omni drafter published).
- **Clearer titles/subtitles/search:** Updated `AssistantModelCatalog.swift` and `ModelDownloadCenter.swift` so searching `"dflash"` in Models filters exclusively to the 4 DFlash2-compatible items.
- **Regression test:** Added `test_dflash2MarkingDistinguishesSupportedTargetsAndDraftersFromOmni()` in `IOSLocalLLMTests/LFM3CatalogTests.swift`.

## Verification

- `xcodebuild -workspace TokenAI.xcworkspace -scheme TokenAI -destination 'generic/platform=iOS' CODE_SIGN_ALLOWED=NO build-for-testing` — `** TEST BUILD SUCCEEDED **`.
- `python3 scripts/verify_appstore.py --source` — passed.
- `./scripts/validate_open_source.sh` — passed (1,596 keys, 14 languages; 29 brand icons; repo hygiene).
- `swift test --package-path Packages/VoiceAgentOrb` — 25/25 passed.
- `./scripts/test_minicpm_v47.sh`, `--lfm3-experimental`, `--lfm3-omni` — 91/91 passed in each mode.
- Signed export: `ONDEVICE_APPSTORE_XCODE_BUILD=27C47 ./scripts/build_appstore.sh --enable-pcc --qwen4 PUH4GMFV56` — `verify_appstore.py --app`, `verify_foundationmodels_symbols.sh` (176 symbols, 0 missing/deprecated), and `verify_appstore.py --distribution` passed.
- App Store Connect:
  - Build ID `daf5ac96-2b24-4158-a633-d22e3f3e3dde`, `processingState=VALID`, `expired=false`, `usesNonExemptEncryption=false`.
  - `en-US` TestFlight "What to Test" notes updated (`betaBuildLocalizations` ID `c3e07c96-c99f-4af4-bfc5-4923b9caa90c`).

## Artifact

- IPA: `build/appstore/2.6.4-156/export/TokenAI.ipa` (`101,114,743` bytes)
- SHA-256: `2dc995dcfcc0b36bfbea5b3f029a1149c61845d12edb7553224dbd329268a376`
- Source commit: `7eb5965a81444176c6fae3a12c281f66d97d8749`
- Upload receipt: `upload-receipt.json`
- TestFlight notes: `testflight-notes-en-US.txt`
