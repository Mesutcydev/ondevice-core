# Token AI 2.6.2 (137) — TestFlight release

## Changes (on top of 2.6.2 (136))

- **iOS Game Mode opt-in** — `LSSupportsGameMode: true` in the app Info.plist
  (iOS 18.6+): iOS suppresses background activity and prioritizes CPU time
  while the app runs, for steadier on-device inference throughput.
- **Expert cache setting + live readouts** — Runtime details sheet
  (status bar → info) gains a Performance section: live Expert cache and
  Memory available values (mirror of the GGUF context breadcrumb), plus a
  manual Expert cache override (Auto / 256 MB / 512 MB / 1 GB / 1.5 GB /
  2 GB / 3 GB). Manual picks are clamped into the same Jetsam-safe envelope
  as the auto budget (≤ half of spare RAM/Metal), so an aggressive value can
  lower the expert hit rate but never crowds Jetsam; the existing
  auto-drop-to-0 on init refusal still applies. Applied on next model reload.
- **Fast mode toggle** — shown on the Qwen4 35B rows in the runtime sheet:
  swaps the selection between the NVFP4 Q8-trunk tier (quality) and the
  UD-IQ1_S tier (speed) via the service's switchTo drain-load path,
  persisting as default. Mirrors the reference app's in-chat switch.
- The TestFlight notes describe these features without naming other apps.

## Verification

- Focused device suites after the changes: **22/22 pass** (Qwen4SupportTests
  21 + HFDownloadScope), incremental device build **BUILD SUCCEEDED**.
- Release preflights: `validate_open_source.sh` ✓, `verify_appstore.py
  --source` ✓, `scripts/tests` unittest ✓, VoiceAgentOrb 25 tests ✓.
- IPA gate: CFBundleShortVersionString 2.6.2 / CFBundleVersion 137;
  **`LSSupportsGameMode = true` present in the packaged Info.plist**; app
  entitlements verified (pcc, increased-memory-limit,
  extended-virtual-addressing, app group, beta-reports-active,
  get-task-allow: false); llama.framework exports 8 `tokai_spec_*` symbols.
- Pods restored after another `build/local-pods` wipe (from
  `Pods/Local Podspecs`, lock unchanged at onnxruntime 1.24.2).

## Build / upload

- Archive: `build/appstore/2.6.2-137/export/TokenAI.ipa`, Xcode 27.2 (27B52),
  variant `--enable-pcc --qwen4`, team PUH4GMFV56.
- Upload committed; buildId `291ac910-c1b2-4e39-863f-f01c67405c65`;
  `processingState: VALID`; `internalBuildState: IN_BETA_TESTING`; train
  2.6.2 (open — no App Store version exists for it yet, so the same-train
  TestFlight upload needed no marketing bump); TestFlight notes attached for
  all 15 locales (read-back verified, zero empty, no other-app references).
- IPA SHA-256: `bccdfc4a9963e1de64361d59211c8f8740be983fccddff752d3f97286b85acba`

## App Store track

Not submitted. 2.6.1 (135) remains `PENDING_DEVELOPER_RELEASE` (approved,
awaiting the developer's manual release); 2.6.2 (136/137) are TestFlight
only. When 2.6.1 is released, a 2.6.2 App Store version can be created and
submitted for review.

### 2026-12-12 — App Store version 2.6.2 created, copy set, NOT submitted

After 2.6.1 went READY_FOR_SALE, App Store version 2.6.2
(`57eae280-b497-4759-9ff2-0f55b5fcb1d4`, PREPARE_FOR_SUBMISSION, manual
release) was created/updated copying base metadata from 2.6.1 in 11 locales
and attaching build 137 (read back: attached build 137, VALID).

What's New + Promotional Text were set in all 11 App Store locales
(en-US, tr, de-DE, es-ES, pt-PT, ro, el, ru, hi, ar-SA, ja) and verified by
read-back (byte-identical to the payload in all 11, every promo ≤ 170 chars):
- Qwen4 35B A3B in NVFP4 — two bullets sourced from the catalog constants
  (`Qwen4Catalog.nvfp4Q8T*`: 43.87 GB download, ~4.6 GB resident Q8-trunk
  hybrid, 12 GB+ iPhone & Mac, 8,192/4,096 tokens, thinking + tools, Metal
  NVFP4 verified ≈1 % vs the F32 reference).
- Game Mode, the runtime Performance section (live Expert cache +
  Memory available, manual Expert cache size), and the Qwen4 35B Fast mode
  toggle — adapted from this build's translated TestFlight notes.
Stale version-2.3 staging bullets (Bonsai 2.5) were dropped from the copy.

The staged copy now lives in `AppStoreMetadata/TokenAI-2.6.2/` (moved from
`TokenAI-2.3/` via `git mv`; content matches the pushed copy). The version
waits for the owner to submit for review.
