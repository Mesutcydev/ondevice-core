# Audit follow-up implementation — 2026-12-17

Implements the fixes suggested by the 2026-12-17 audit of `harden-les-loader`
(working tree at build 147 / 2.6.4). Report-only findings that required
product decisions or on-device QA are listed at the end as deferred.

## Backup / restore point

- `c2a51b0` — backup commit of the shipped 2.6.3/2.6.4 working state
  (builds 142–147) before any edits.
- Branch + tag `backup/pre-audit-2026-12-17` point at `c2a51b0`.
- Full repository bundle:
  `~/Desktop/backups/OnDeviceMax-pre-audit-2.6.4-147-2026-12-17.bundle`
  (restore with `git clone <bundle>`).

## Implemented

| Area | Change | Files |
| --- | --- | --- |
| Release provenance | Build script refuses dirty git trees before archiving (`ONDEVICE_ALLOW_DIRTY_TREE=YES` override) and records `source-commit.txt` in each release folder. Backfilled artifact receipts for 144, 145, 146 (locally verifiable size/SHA-256/version; ASC upload receipts absent from the tree are marked as such). | `scripts/build_appstore.sh`, `Docs/Releases/TokenAI-2.6.2-144/`, `TokenAI-2.6.3-145/`, `TokenAI-2.6.3-146/` |
| Docs/licence | Qwen4 NVFP4 notice now matches the downloader allowlist (README only; repo has no LICENSE file); SBOM creation date updated to 2.6.4 date. | `THIRD_PARTY_NOTICES.md`, `SBOM.spdx.json` |
| Native LES patch | `create_packed_carrier` ignores buffer-type overrides whose name contains `REPACK` (LES views read raw carrier bytes). Eager mmap prefetch is disabled only for expert-routed override patterns (`_exps`); other tensor overrides keep prefetch. Patch regenerated against the pristine `b13145` tarball + 4 patches with apply/reverse check; `llama.xcframework` rebuilt for device, simulator and Mac Catalyst; `build_qwen4_runtime.sh --check` now verifies all 5 stamped patch hashes. | `Patches/llama.cpp-b13145-les-inplace.patch`, `scripts/build_qwen4_runtime.sh`, `build/Qwen4PrismNative/` (untracked artifact) |
| On-demand GGUF vision | Projector attach is retried at image-send time; the send path checks live projector admission before choosing native vision vs grounding (`prepareVisionChatForImageSend`). `visionMemoryUnavailable` detaches the projector and refreshes capability instead of leaving a permanent dead end. The projector is cached across consecutive image turns only when live headroom covers `loadHeadroomReserve + projectorBytes`; freed on failed/cancelled turns, text/continue/prewarm turns, low headroom, detach, and deinit. | `Services/LlamaCpp/LlamaCppBridge.swift`, `Services/CodingAssistantService.swift`, `Views/CodingAssistantView.swift` |
| Candidate discovery / I/O | `installedVisionCandidates()` adds installed-registry GGUF+mmproj / Hub-cached VLMs when the owning runtime can resolve them, and caches results for 2 s keyed by a light signature (invalidated immediately by install/registry/settings changes). | `Services/AssistantVisionPolicy.swift` |
| Metal probe | `decodesOneToken` now captures only `ggml_metal_` error lines (prefix filter) during its single decode + synchronize probe, so unrelated error-level chatter cannot force a GPU→CPU fallback. | `Services/LlamaCpp/LlamaCppBridge.swift` |
| Multimodal pruning tests | Pruning decision extracted to pure `LlamaCppVLM.multimodalFitDecision(roles:promptTokens:configuredContextSize:maxTokens:)`; tests cover fits, oldest-drop, newest-turn preservation, and too-long; marker-prep tests cover assistant/plain-user stripping and image-only turns. | `Services/LlamaCpp/LlamaCppBridge.swift`, `IOSLocalLLMTests/AssistantVisionPolicyTests.swift` |
| Downloader | Optional README/LICENSE rule matching is prefix-based and present optional docs are included in the ready byte/file totals without gating readiness. Covered by new tests. | `Services/HFModelDownloadManager.swift`, `IOSLocalLLMTests/Qwen4SupportTests.swift` |
| Branding / UI | Anthropic vendor-token fallback maps to `.anthropic`; brand asset validator checks every case has a unique imageset with matching `template-rendering-intent` and normalized SVG; drawer initial sync uses an explicit flag inside the `initial: true` change handler (replacing `oldValue == presented`; later refined from the interim `onAppear` attempt). | `Packages/OnDeviceUI/.../ODModelBrand.swift`, `ODWorkbench.swift`, `scripts/verify_brand_assets.py`, `scripts/validate_open_source.sh`, `PresentationContractsTests.swift` |
| Metrics helper | Six duplicated live-metric reset blocks now call `resetLiveRuntimeMetrics(availableBytes:)`. | `Services/CodingAssistantService.swift` |

## Implemented — follow-up pass (closes the earlier deferred list)

| Area | Change | Files |
| --- | --- | --- |
| Capability tiers | `VisionCandidate.capabilityTier` derived from family + parsed parameter count (`parameterBillions`, `familyCapabilityBonus`, `inferredCapabilityTier`) with the byte proxy as tiebreak, so quantization size alone cannot outrank a stronger family/size. Ranking tests cover parser cases, quant independence, cross-family ordering and opaque-name fallback. | `Services/AssistantVisionPolicy.swift`, `IOSLocalLLMTests/AssistantVisionPolicyTests.swift` |
| Multimodal cross-turn KV reuse | Standard-profile GGUF chat now caches the evaluated prompt's chunk signatures (text token IDs / image content hash + position spans) and, on the next image turn, keeps the longest matching complete-chunk prefix in the KV cache (`llama_memory_seq_rm` + `mtmd_helper_eval_chunk_single` suffix loop), skipping re-encoding earlier images. Falls back to full clear/prefill on any mismatch or failure; state is invalidated on text/continue/prewarm turns, projector changes, and failed turns. Pure prefix matcher tested. | `Services/LlamaCpp/LlamaCppBridge.swift`, `IOSLocalLLMTests/AssistantVisionPolicyTests.swift` |
| Staged-folder identity | Lossy basename candidates (`HFModels/<name>`, `LLMModels/<name>`, `FastVLMModels/<name>`) now verify the folder's `.repoID` sidecar against the requested repo (missing/blank sidecar keeps legacy eligibility), preventing cross-org folder collisions. Covered by unit test. | `Models/ModelCatalogTypes.swift`, `Services/LlamaCpp/LlamaCppVLMService.swift`, `Services/LensInferenceLoop.swift`, `IOSLocalLLMTests/Qwen4SupportTests.swift` |
| Lens first-run | Verified already implemented: `ODLensView` shows "Vision model required — Choose a model to analyze images" and routes both the selector and primary action to `.selectLensModel` when no visual model is installed. No change needed. | — |
| QA harness | Fixed stale `QA/NativeUI` project inputs (missing `AnswerComponents`, `AnswerComponentCards`, `ModelStoragePaths`, `MiniCPM5Catalog`/`Qwen4Catalog`/`KToggle` review stubs, `AppSettings.resolvedColorScheme` stub) so the native review host compiles again on iOS 27 simulator. | `QA/NativeUI/project.yml`, `QA/NativeUI/HostStubs.swift` |
| Drawer sync | Replaced the `oldValue == presented` initial-sync trick with an explicit `hasSyncedDrawerPresentation` flag inside the `initial: true` change handler (equivalent timing, no onAppear race). | `Packages/OnDeviceUI/Sources/OnDeviceUI/ODWorkbench.swift` |

## Verification performed (2026-12-17)

- `xcodebuild build-for-testing -workspace TokenAI.xcworkspace -scheme TokenAI
  -destination 'generic/platform=iOS' -derivedDataPath build/appstore/DerivedData
  CODE_SIGNING_ALLOWED=NO` → **TEST BUILD SUCCEEDED** (0 errors), run after all
  Swift/test edits in this change set (including the follow-up pass).
- `xcodebuild test -scheme OnDeviceUI -destination 'platform=iOS Simulator,id=C3FBB495-…'`
  → **26 tests in 2 suites passed** (brand asset bundle resolution, brand
  mapping, drawer physics/host mount, localization, etc.).
- Native runtime rebuild (`./scripts/build_qwen4_runtime.sh`) → all slices built,
  "Qwen4 + PTQ1_0 runtime is ready"; `runtime-version.json` now stamps
  `les_patch_sha256 = 4867d0dcf9223b93fdd7d00e8ca0e1b2635ba276c658cd4271ca905a5c7de9e1`.
- `./scripts/build_qwen4_runtime.sh --check` → passed; the new hash check was
  confirmed to fail before the rebuild and pass after.
- New LES patch verified `git apply --check` on a fresh pristine extraction +
  4 patches and `git apply --reverse --check` against the build tree.
- `./scripts/validate_open_source.sh` → passed (1,596 keys / 14 languages;
  brand asset check: 29 icons, template/original intents match).
- `python3 scripts/verify_appstore.py --source` → passed.
- `python3 scripts/verify_brand_assets.py` → passed (29 icons).
- `QA/NativeUI` focused simulator runs: `testChatsAndDrawerShowRecentsAndWorkspaces`
  passed after harness repair; `testDrawerLayoutPersistsAcrossLaunches`,
  `testSidebarDarkOLEDAndAccessibleControls` and `testSidebarSearchAndEdgeGestures`
  still fail on this iOS 27.2 simulator with pre-existing layout/gesture
  assertions (52.67 vs 52 pt row height; synthetic edge-pan swipe not opening the
  drawer; off-screen "Search chats" at x = −52.7) — the shipped 2.6.4 drawer
  code and gesture recognizer are unchanged by this audit, so these need a
  physical-device pass before treating them as regressions.
- On-device XCTest suite was not run (no physical iPhone attached; Simulator
  cannot build the app because CoreAI is device-only).

## Corrections to the audit report

- Finding 8 (promotion gate mismatch): `LensInferenceLoop.requiredVisionLoadBytes`
  already mirrors `switchTo`'s phase-aware `requiredLoadBytes` math, and
  `promoteToSharedVisionIfPossible` uses it. No code change was needed.
- Finding 9 (main-thread filesystem I/O): mitigated with a 2 s signature-keyed
  candidate cache rather than an async API refactor; call sites remain
  synchronous.
- Finding 10 (`odWorkspaceVisible`): the environment value is applied to the
  drawer subtree (it marks the drawer content visible when presented), not to
  retained workspaces; no change was made for that specific claim.

## Remaining (device-only)

1. Physical-device acceptance of cross-turn multimodal prefix reuse (tok/s gain
   and multi-turn grounding) and of the on-demand projector cache under memory
   pressure.
2. Physical-device QA of drawer edge-swipe arbitration vs horizontal controls,
   VoiceOver after drawer swaps, and RTL (the simulator suite above is not clean
   for unrelated pre-existing assertions).

