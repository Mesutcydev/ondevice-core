# Token AI 2.6.2 (138) — TestFlight release

## Changes (on top of 2.6.2 (137))

- **Game Mode opt-in removed for guideline compliance.** On-device
  verification of build 137 showed iOS only activates Game Mode for
  Games-category apps, and enabling it in a non-game app risks App Review
  rejection (guideline 2.3.1). `LSSupportsGameMode` is removed from 138+;
  TestFlight build 137 remains as shipped. The status-bar pill seen in the
  reference app's screenshots is a Live Activity, not Game Mode.
- **SmolVLM2 no longer bundled** (−520 MB download size): Lens installs it
  on demand from the Download Center's curated row on first use. The
  intentional absence is now logged as a notice instead of an error.
- **Prefill chunk log fix**: the per-chunk index no longer pairs with a
  per-range denominator; the complete line reports the actual chunk count
  across all checkpoint-split ranges.
- **Switch-rollback cooldown**: `switchTo` skips identical retries of a
  target that failed within the last 10 s — the field trail showed three
  rollbacks in 1.5 s when a stale saved default was re-attempted by
  multiple UI observers.
- Carried from 137: runtime sheet live Expert cache / Memory available
  readouts, manual Expert cache override (Auto / 256 MB – 3 GB, clamped to
  the same Jetsam-safe envelope), Fast mode toggle on the Qwen4 35B rows.
- Unit test added for the Expert cache override clamping
  (`test_ggufPerformanceTuningMoECacheOverrideClampedToSafeEnvelope`).

## Verification

- Focused device suites after the fixes: **23/23 pass** (Qwen4SupportTests
  22 incl. the new override test, HFDownloadScope), parse checks green.
- Release preflights (137 flow): `validate_open_source.sh` ✓,
  `verify_appstore.py --source` ✓, `scripts/tests` ✓, VoiceAgentOrb 25 ✓.
- IPA gate: CFBundleShortVersionString 2.6.2 / CFBundleVersion 138;
  **`LSSupportsGameMode` confirmed ABSENT** from the packaged Info.plist;
  BundledVLM correctly absent (IPA back to ~979.9 MB); app entitlements
  verified (pcc, increased-memory-limit, extended-virtual-addressing, app
  group, beta-reports-active, get-task-allow: false); 8 `tokai_spec_*`
  symbols in llama.framework.
- Pods: `build/local-pods` restored again this session (wiped by the
  recurring cleaner) from `Pods/Local Podspecs`; lock unchanged
  (onnxruntime 1.24.2).

## Build / upload

- Archive: `build/appstore/2.6.2-138/export/TokenAI.ipa`, Xcode 27.2 (27B52),
  variant `--enable-pcc --qwen4`, team PUH4GMFV56.
- Upload committed; buildId `c9789ad3-3935-4a48-955d-94c0f9337288`;
  `processingState: VALID`; `internalBuildState: IN_BETA_TESTING`; TestFlight
  notes attached for all 15 locales (read-back verified, zero empty, no
  other-app references).
- IPA SHA-256: `57aa9add24ae439a1ba1d2c0128017015043c2cb067c921fcb4ee1c221244457`

## App Store track

Not submitted. 2.6.1 (135) remains `PENDING_DEVELOPER_RELEASE`; 2.6.2
(136–138) are TestFlight only. When 2.6.1 is released, create the 2.6.2 App
Store version for the current build and submit for review.
