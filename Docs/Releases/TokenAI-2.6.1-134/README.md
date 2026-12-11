# Token AI 2.6.1 (134)

Released 2026-12-11. Train 2.6 was closed (`READY_FOR_DISTRIBUTION`), so this
iPad-support fix ships on a new 2.6.1 train.

## Changes

- Native iPad support: `TARGETED_DEVICE_FAMILY` is now `1,2` (universal) for the
  app, share extension and UI tests, and iPad declares all four orientations via
  `UISupportedInterfaceOrientations~ipad`. On iPad the app launches upright in
  every orientation instead of the iPhone compatibility window that started
  rotated 90°; the `OnDeviceWorkbench` pinned-sidebar layout takes over at
  regular widths. iPhone stays portrait-only and unchanged. Build 133
  metadata/CHANGELOG otherwise untouched.
- Version train bump 2.6 → 2.6.1 in `project.yml`, `codemeta.json`,
  `CITATION.cff`, `SBOM.spdx.json`, `CHANGELOG.md` (required because 2.6 closed).

## Preflight

- `scripts/validate_open_source.sh`: pass (1596 localization keys, 14 languages).
- `scripts/verify_appstore.py --source`: pass.
- `scripts/tests` unittest: 39 tests OK.
- `swift test --package-path Packages/VoiceAgentOrb`: 25 tests OK.
- Archive: `build_appstore.sh --enable-pcc --qwen4` on Xcode 27.2 (27B52),
  Qwen4 runtime `build/Qwen4PrismNative` (b13032 + PTQ1_0).

## Upload gates

- Exported IPA: `export/TokenAI.ipa`, SHA-256
  `05379f28d5996b68f75badadb4066dcba9eb892157e28bb094eb668e1b6d9928`
  (85,758,853 bytes).
- Entitlement diff vs 2.6 (133): TokenAI.app, TokenAIDownloads.appex,
  TokenAIShare.appex all byte-identical; PCC grant, increased-memory-limit,
  extended-virtual-addressing, group, `beta-reports-active: true`,
  `get-task-allow: false` all retained.
- Built `Info.plist` verified: `CFBundleShortVersionString` 2.6.1,
  `CFBundleVersion` 134, `UISupportedInterfaceOrientations~ipad` = all four.

## App Store Connect

- Build id `448837e2-b85b-4503-ae01-518d29b87443` — processingState `VALID`,
  internalBuildState `IN_BETA_TESTING`.
- TestFlight What to Test attached for all 15 build locales (en-US set at
  upload; 14 added via `asc builds test-notes update`).
- App Store version 2.6.1 created (id `7d4194a6-28a3-4aa2-840a-4614ed0e45e2`),
  build 134 attached, metadata copied from 2.6; What's New + Promotional Text
  overwritten with the iPad copy for all 11 live locales (en-US, tr, de-DE,
  es-ES, pt-PT, ru, ar-SA, el, ro, hi, ja); read back — zero empty entries, all
  promotional texts ≤170 chars.
- `asc validate`: 0 errors, 0 blocking, 16 warnings (pre-existing keyword
  overlap across locales), 4 infos.
- Not yet submitted for review (manual release type).

## Notes for the next submission

- The app is now universal, so App Store Connect will expect iPad screenshots
  (`APP_IPAD_PRO_3GEN_129`) for locales before review — the validator flags
  this as unverified info; capture iPad screenshots before submitting.
- App Privacy publish state must be confirmed in ASC before submission.
