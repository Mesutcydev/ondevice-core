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
| Branding / UI | Anthropic vendor-token fallback maps to `.anthropic`; brand asset validator checks every case has a unique imageset with matching `template-rendering-intent` and normalized SVG; drawer initial state uses `onAppear { snap }` instead of `oldValue == presented`. | `Packages/OnDeviceUI/.../ODModelBrand.swift`, `ODWorkbench.swift`, `scripts/verify_brand_assets.py`, `scripts/validate_open_source.sh`, `PresentationContractsTests.swift` |
| Metrics helper | Six duplicated live-metric reset blocks now call `resetLiveRuntimeMetrics(availableBytes:)`. | `Services/CodingAssistantService.swift` |

## Verification performed (2026-12-17)

- `xcodebuild build-for-testing -workspace TokenAI.xcworkspace -scheme TokenAI
  -destination 'generic/platform=iOS' -derivedDataPath build/appstore/DerivedData
  CODE_SIGNING_ALLOWED=NO` → **TEST BUILD SUCCEEDED** (0 errors), run after all
  Swift/test edits in this change set.
- `./scripts/build_qwen4_runtime.sh` → rebuilt all slices and printed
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
- On-device XCTest suite was not run (no iPhone attached to this audit
  session); Simulator cannot build the app because CoreAI is device-only.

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

## Deferred (needs product decision or on-device QA)

1. Capability ranking by explicit tiers instead of `approxRAMBytes`
   (quality-vs-memory ordering is a product decision).
2. Cross-turn image/KV prefix reuse for multimodal chat (projector reuse is
   implemented; re-encoding prior images each turn remains).
3. On-device QA matrix for drawer gesture arbitration vs horizontal controls,
   VoiceOver after drawer swaps, and RTL.
4. `LlamaCppVLMService.stagedDirectory` basename candidates
   (`HFModels/<dirName>`, `LLMModels/<dirName>`) can collide across orgs;
   resolving needs a repo-identity marker in staged folders.
5. First-run Lens prompt when SmolVLM2 is not installed (now download-on-demand).
