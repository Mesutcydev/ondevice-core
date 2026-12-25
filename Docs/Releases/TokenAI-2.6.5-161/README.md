# TokenAI 2.6.5 (161) — Declared Age Range & Sensitive Content Analysis

App Store release build `161` for version `2.6.5` (`VALID`), submitted for App Review on `2026-12-25T18:53:38.574Z` (`WAITING_FOR_REVIEW`, submission ID `10c840a8-acea-4f87-ba15-2bf9e1724d82`). Source commit: `dcfd4af`.

## What changed on top of 2.6.5 (160)

- **Declared Age Range API (California AB 1043 / Jan 1, 2027):** Integrated `DeclaredAgeRange` with statutory age gates `(13, 16, 18)`. In regulated regions, prompts once after legal acceptance and onboarding complete. Accounts under 13 are blocked with `Under13GateView` (`Recheck age range`, `Open Settings`, `Privacy policy`). Accounts aged 13–15 (or declined in regulated regions) automatically have Image Studio restricted, with system protections taking precedence over the local parent PIN. Manual check exposed in Settings → Parental controls.
- **On-device Sensitive Content Analysis:** Wired `SensitiveContentGuard.analyze(image:)` into `ImageGenerationService` before saving or displaying generated images when enabled in iOS Settings.
- **Entitlements & Legal Disclosures:** Enabled `com.apple.developer.declared-age-range` and `com.apple.developer.sensitivecontentanalysis.client` (`["analysis"]`) across all app entitlements files (enforced by `scripts/verify_appstore.py`) and updated `LegalDocuments.swift` and `PRIVACY_POLICY.md`.
- **App Store Connect Compliance (`6774354746`, `2.6.5` `appInfo` `834419c1-53da-4623-96d9-e380395ce73c`):**
  - Age Rating: `Shared Location = No`, `Dating and Relationships = No`, `Age Assurance = Yes`, `Parental Controls = Yes`, `SIXTEEN_PLUS` (`16+` globally, `A16` Brazil, `15+` Korea).
  - App Privacy: Confirmed **Published** (`https://mesut.uk/apps/token/privacy`; linked `Search History`, `User ID`, `Other Data Types`).

## Verification

- `python3 -m unittest scripts/tests/test_appstore_verification.py` — 33/33 passed.
- `python3 scripts/verify_appstore.py --source` — passed.
- `QA/NativeUI` `HostContracts` on `iPhone 18 Pro`: `AgeAssuranceTests` 5/5 passed, `AIContentPolicyTests` 5/5 passed, `ParentalControlTests` 3/4 passed (`testProductionKeychainRoundTrip` hit `storageUnavailable` in unsigned QA host).
- Archive & export (`Xcode 27.3 / 27C47`, `--enable-pcc --qwen4`): `verify_appstore.py --app`, `verify_foundationmodels_symbols.sh` (176 symbols, 0 missing/deprecated), and `verify_appstore.py --distribution` passed.
- Signed entitlements verified inside exported `TokenAI.app`:
  - `com.apple.developer.declared-age-range = True`
  - `com.apple.developer.sensitivecontentanalysis.client = ['analysis']`
  - `com.apple.developer.private-cloud-compute = True`
- App Store Connect:
  - Build ID: `7c07d912-ab8f-4963-aa94-5177c6409be8`, `processingState = VALID`, `usesNonExemptEncryption = false`, attached to version `2.6.5` (`ded0bc91-57b5-438d-b0f5-147d3e279cf3`).
  - `asc validate` passed (`0` errors, `0` blocking, `1` non-blocking warning for `APP_IPHONE_DUO` screenshot display type).
  - Submission ID: `10c840a8-acea-4f87-ba15-2bf9e1724d82` (`WAITING_FOR_REVIEW`, manual release after approval).

## Artifact

- IPA: `build/appstore/2.6.5-161/export/TokenAI.ipa` (`101,644,860` bytes)
- SHA-256: `66f9a1ea272258288705e612fefd94d800586fabb0142e184ec33d13c6c2f92c`
- Upload receipt: `build/appstore/2.6.5-161/upload-receipt.json`
- Submission receipt: `build/appstore/2.6.5-161/appstore-submission-receipt.json`
