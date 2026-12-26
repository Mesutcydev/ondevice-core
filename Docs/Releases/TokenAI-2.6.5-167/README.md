# TokenAI 2.6.5 (167) — DFlash2 Mark Beside Download Controls & Badge Search

TestFlight/validation build `167` for version `2.6.5` (`VALID`, `exempt`, **uploaded only — not attached or submitted**). App Store version `2.6.5` (`ded0bc91-57b5-438d-b0f5-147d3e279cf3`) remains `WAITING_FOR_REVIEW` with build `164` (`6585608d-0a99-402b-bb11-73d86d8c64a9`, submission ID `2b4a9a08-a7bd-4aa8-a7a9-6f6d546b5266`). Source commit: `148ce68`.

## What changed on top of 2.6.5 (166)

- **`ODModel.dflash2Badge` helper (`Packages/OnDeviceUI/Sources/OnDeviceUI/Models/ODModels.swift`):**
  - Added `dflash2Badge` returning `"DFlash2"` or `"DFlash2 Drafter"` when present.
- **Model Library download mark & search (`Packages/OnDeviceUI/Sources/OnDeviceUI/Views/ODModelsView.swift`):**
  - Included `model.badges` in the search filter so searching `"DFlash2"` matches all three companion drafters (`Tools`) and all DFlash2-capable targets (`Assistant` / `Lens`).
  - Placed the orange `bolt.fill` `DFlash2` / `DFlash2 Drafter` pill directly beside the **Download** button in the card footer (`ViewThatFits`, plus an accessibility-size stack), suppressing the duplicate badge in the card body while downloadable.
  - Opened `ODModelBadge` from `private` to module-internal for reuse.
- **Model Detail view (`Packages/OnDeviceUI/Sources/OnDeviceUI/Views/ODModelDetailView.swift`):**
  - Rendered `model.badges` in the header and placed `DFlash2` / `DFlash2 Drafter` directly beside **Download model**.
- **Visual Model Picker (`IOSLocalLLM/Views/VisualModelPickerView.swift`):**
  - Added an inline orange `bolt.fill` `DFlash2` pill beside `"tap to download & use"` for LFM3 / Qwen4 targets.
- **Tests (`PresentationContractsTests.swift`, `Qwen4SupportTests.swift`):**
  - Added `dflash2BadgeIdentifiesTargetsAndDraftersOnly()`.
  - Verified `ODBridge.modelBadges(for:)` returns `["DFlash2 Drafter"]` for the Qwen4 drafter and `"DFlash2"` first for Qwen4 35B / Pack of Pups targets.

## Verification

- **Localization & Hygiene:** `python3 scripts/validate_localizations.py` (`1,733` keys, `14` languages) and `./scripts/validate_open_source.sh` (`29` icons) passed.
- **Unit Tests:**
  - `xcodebuild test -scheme OnDeviceUI` on `iPhone 18 Pro` simulator: `29/29` passed.
  - `xcodebuild test` (`LFM3CatalogTests` + `Qwen4SupportTests`) on `xoxo7`: `59` executed, `4` env-gated benchmarks skipped, `0` failures.
- **Archive & Export (`Xcode 27.3 / 27C47`, `build_appstore.sh --enable-pcc --qwen4 PUH4GMFV56` + `ExportOptions-manual.plist`):**
  - `verify_appstore.py --source`, `verify_appstore.py --app`, `verify_foundationmodels_symbols.sh` (`176` symbols, 0 missing/deprecated), and `verify_appstore.py --app <ipa-app> --distribution --team-id PUH4GMFV56 --expected-version 2.6.5 --expected-build 167` passed.
  - Signed entitlements verified identical to `164`–`166`: `declared-age-range = true`, `sensitivecontentanalysis.client = ['analysis']`, `private-cloud-compute = true`, `extended-virtual-addressing = true`, `increased-memory-limit = true`, `application-groups = ['group.com.token.TokenAI']`, `beta-reports-active = true`, `get-task-allow = false`.
- **App Store Connect (uploaded only — not submitted):**
  - Build ID: `cc620b46-5fa7-4812-ae2d-9c44fa6ab984` (`VALID`, `usesNonExemptEncryption = false`, `minOsVersion = 27.0`, expires `2027-03-26T15:35:55-07:00`).

## Artifact

- IPA: `build/appstore/2.6.5-167/export/TokenAI.ipa` (`101,902,495` bytes)
- SHA-256: `bc5119c5a351e5b10e933e74a00a8ce7469c2dcd9cdce8490dfe684f548aaaa8`
- Upload receipt: `build/appstore/2.6.5-167/upload-receipt.json`
