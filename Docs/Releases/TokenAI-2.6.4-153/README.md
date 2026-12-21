# TokenAI 2.6.4 (153) — OmarchySplashKit TOKEN unstable launch splash

TestFlight build `153` for version `2.6.4` (`VALID`, `IN_BETA_TESTING`), with `en-US` TestFlight "What to Test" notes updated. Source commit: `dce3a7c00f124a5dec3bda9412b2ea131309a478`.

Not attached to App Store version `2.6.4` or submitted for App Review.

## What changed on top of 152

- **Vendored `OmarchySplashKit` package** (`Packages/OmarchySplashKit/`): local Swift package providing the 120Hz block-art splash engine, `.unstable` effect, `.vantablack` theme, and `.omarchySplashOverlay` modifier.
- **New cold-launch splash screen**: `IOSLocalLLMApp` attaches `.omarchySplashOverlay(isPresented: $isShowingSplash, configuration: LaunchSplash.configuration)` directly to the root `ZStack` with `text: "TOKEN"`, `effect: .unstable`, `theme: .vantablack`, `duration: 2.2`, `holdDuration: 0.7`, `glowIntensity: 0.44` (`looping: false`, tap-to-skip enabled, Reduce Motion respected).
- **Launch background alignment**: Updated `LaunchBackground.colorset` (`universal` and `dark`) from `#0B0C10` to `#000000` so the system launch screen transitions seamlessly into `.vantablack`.
- **QA fixture & contract tests**: Added `-splash-progress` / `-splash-overlay` support in `QA/NativeUI/ReviewApp.swift` and `LaunchSplashContractTests` in `QA/NativeUI/HostContracts/LaunchSplashContractTests.swift`.

## Verification

- `swift test --package-path Packages/OmarchySplashKit` — 7/7 passed.
- `swift test --package-path Packages/VoiceAgentOrb` — 25/25 passed.
- `QA/NativeUI` `HostContracts/LaunchSplashContractTests` (`iPhone 17e` simulator) — 2/2 passed.
- Visual simulator QA (`iPhone 17e`): verified overheat (`p=0.25`), blast (`p=0.50`), settled (`p=1.0`), and auto-dismiss overlay states on `#000000`.
- `./scripts/validate_open_source.sh` — passed (1,596 keys, 14 languages; 29 brand icons; repo hygiene).
- Signed export: `ONDEVICE_APPSTORE_XCODE_BUILD=27C47 ./scripts/build_appstore.sh --enable-pcc --qwen4 PUH4GMFV56` — `verify_appstore.py --source`, `verify_appstore.py --app`, `verify_foundationmodels_symbols.sh` (176 symbols, 0 missing/deprecated), and `verify_appstore.py --distribution` passed.
- App Store Connect:
  - Build ID `2e3bf72d-e9ed-427a-a40a-209c4e54a831`, `processingState=VALID`, `internalBuildState=IN_BETA_TESTING`, `externalBuildState=READY_FOR_BETA_SUBMISSION`, `autoNotifyEnabled=true`, `usesNonExemptEncryption=false`.
  - `en-US` TestFlight "What to Test" notes updated (`betaBuildLocalizations` ID `8cf17464-b46e-4fea-8df2-68a138e094e3`).

## Artifact

- IPA: `build/appstore/2.6.4-153/export/TokenAI.ipa` (`100,994,316` bytes)
- SHA-256: `ee646bb503bb508110ae58285227771cddc20df5e732680a8ae12bdd3380b2cf`
- Source commit: `dce3a7c00f124a5dec3bda9412b2ea131309a478`
- Upload receipt: `upload-receipt.json`
- TestFlight notes: `testflight-notes-en-US.txt`
