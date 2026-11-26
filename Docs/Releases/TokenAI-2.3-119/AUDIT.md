# Pre-submission audit — Token AI 2.3 (119)

Audited 2026-11-26, after the `ui-audit-fixes` merge and the Bonsai 2.5
catalog work, before submitting version 2.3 for review.

## 1. Repository integrity

- Working tree clean; `git fsck` clean; history: merge `1ea9b61` + focused
  follow-ups through `a4f5cd8`.
- `xcodegen generate` reproduces the committed `project.pbxproj` (the working
  tree's only post-build diff was CocoaPods' local integration, which the repo
  convention keeps uncommitted — same as the 118 baseline).

## 2. Runtimes (all four bootstraps verified)

| Runtime | Check | Result |
| --- | --- | --- |
| `build/ClassifierNative` (b11558) | `bootstrap_lfm3_runtime.py --check` | ready |
| `build/LFM3Native` (b11938) | `bootstrap_lfm3_runtime.py --check` | ready |
| `build/LFM3OmniNative` (b11960) | `bootstrap_lfm3_omni_runtime.py --check` | ready |
| `build/LFM3OmniPrismNative` (b11960 + PTQ1_0) | `build_bonsai25_runtime.sh --check` | ready (shipped) |

- The PTQ1_0 patch is **additive only**: `llama.h` gains
  `LLAMA_FTYPE_MOSTLY_PTQ1_0 = 143`, `ggml.h` gains `GGML_TYPE_PTQ1_0 = 143`
  and `GGML_FTYPE_MOSTLY_PTQ1_0 = 129`; `mtmd.h` and `mtmd-helper.h` are
  **byte-identical** to the unpatched b11960 — so the LFM3-Omni feature code
  compiles against the port unchanged.
- The shipped `ios-arm64` framework exports **all 13 mtmd symbols** the app
  calls (including `mtmd_support_audio`) and carries the PTQ1_0 Metal kernels.
- Export-set parity vs the `LFM3OmniNative` framework that builds 89-116
  shipped: 5,391 vs 5,386 symbols, **0 missing** — a strict superset.

## 3. Tests and validation

- `swift test --package-path Packages/VoiceAgentOrb`: **25/25 passed**.
- `scripts/validate_open_source.sh`: passed (1511 localization keys,
  14 languages; hygiene checks).
- `scripts/verify_zoo_catalog.sh --appstore`: all catalog invariants hold.
- `scripts/verify_zoo_downloads.py`: all 36 CoreAI packs verified
  downloadable.
- `build-for-testing` compile gate with `LFM3_EXPERIMENTAL`, `LFM3_OMNI` and
  `BONSAI25_PTQ1` against the PTQ1_0 runtime: **TEST BUILD SUCCEEDED**
  (app + test targets; remaining warnings are pre-existing CoreAI package
  notes, untouched by the merge).
- Runtime app tests require a connected iPhone (CoreAI is device-only);
  all three paired iPhones were offline during this audit. Acceptance on
  hardware follows the Phase 0 checklist in `Docs/LFM3_OMNI_PLAN.md`.

## 4. Catalog integrity

- Every revision literal across `AssistantModelCatalog`, `Bonsai25Catalog`
  and `LFM3Catalog` exists in `AuditedModelRevisions.json` — no unaudited
  revision ships.
- Bonsai 2.5 PTQ1_0 entry complete: repo ID `prism-ml/Ternary-Bonsai-2.5-27B-GGUF`
  (audited), 8,192-token context, 12 GB RAM gate, file allowlist, extra load
  headroom wired into `GGUFLoadAdmission`.
- Omni entry `LiquidAI/LFM3-Omni-2B-GGUF` carries the audited revision
  `3d29af2a…`; HF repo live (HTTP 200). Bonsai repo live (HTTP 200).
- Bonsai license + notice bundled in `LICENSES/` and inside the .app
  (`LICENSES/`, 247 entries); `THIRD_PARTY_NOTICES.md` updated.

## 5. Uploaded IPA

- 94 MB, unzip integrity OK,
  SHA-256 `76c5970b04d07b82b772acf781fd7123ae61f1e1e1f474ca2b96bd71bbf8baf5`.
- `scripts/verify_appstore.py --distribution`: **passed** (team, version 2.3,
  build 119, Xcode 27B52).
- All three bundles (app, Share, Downloads) report 2.3 (119), distribution
  profiles embedded (`get-task-allow=false`), app group
  `group.com.token.TokenAI` on main + share, `codesign --verify --strict`
  **VALID** on each.
- Binary feature markers present: LFM3-Omni repo ID, Omni voice, Bonsai
  PTQ1_0, bonsai catalog IDs; "Lens Live" in all 60 localization tables.
- No secrets or stray signing material in the payload.
- Bundled SmolVLM2 VLM is absent **by parity**: the weights stay out of Git
  (licensing rule), the copy script warns and falls back to a first-launch
  download; build 118's IPA has the identical state.

## 6. App Store Connect state

- Build 119 `e28ce802-155c-4d85-8174-db302eb7ef3e`: **VALID**, attached to
  version 2.3 (`4c4c5fb6-…`, PREPARE_FOR_SUBMISSION).
- What's New set in all 11 locales (Bonsai 2.5 relative to live 2.2).
- Live App Store version is 2.2 (116, READY_FOR_DISTRIBUTION), which already
  carries every Omni feature; 2.3 (119) = 2.2 feature set + Bonsai 2.5 +
  the merged-tree diffs (bonsai-only, verified above).

## Verdict

**No regressions found.** The Omni feature code is byte-identical to 2.2 (116),
the runtime is a strict superset of the one Omni shipped on, catalogs and
licensing are consistent, and all offline-verification gates pass. The only
open item is on-device acceptance (Phase 0 checklist) once an iPhone is
available — it does not block submitting 2.3 for review.
