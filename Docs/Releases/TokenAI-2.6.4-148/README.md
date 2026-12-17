# TokenAI 2.6.4 (148) — vision routing audit follow-ups

Build 148 of the `2.6.4` TestFlight train (same marketing version; no App Store
`2.6.4` version exists yet, only TestFlight builds). Source commit:
`3200a324399fef4db1aef89d4e77a1069adff55e`.

This build ships the 2026-12-17 audit fixes on top of 147 (`Docs/AUDIT-FIXES-2026-12-17.md`).

## What changed on top of 147

- **Vision-routing reliability**:
  - On-demand GGUF `mmproj` projectors are retried at image-send time when
    headroom opens up, and the send path checks live projector admission before
    choosing native vision vs grounding (`prepareVisionChatForImageSend`).
  - `visionMemoryUnavailable` now detaches the projector and refreshes
    capability so the next image send grounds instead of dead-ending.
  - The projector is cached across consecutive image turns only while live
    headroom covers the app reserve plus its footprint; freed on failed/text
    turns, low memory, detach, and unload.
  - Candidate discovery adds installed-registry GGUF+mmproj / Hub-cached VLMs
    and snapshots candidates for 2 s keyed by a light signature.
  - `decodesOneToken` only counts `ggml_metal_` error lines as residency
    failures.
- **Capability-tier ranking**: vision candidates are ranked by model family +
  parsed parameter count (`capabilityTier`), byte size only as tiebreak.
- **Cross-turn multimodal KV prefix reuse**: standard-profile GGUF image chats
  keep the longest matching complete-chunk prefix of the previous prompt (text
  token IDs, image content hash + position spans) in the KV cache via
  `llama_memory_seq_rm` + per-chunk suffix eval, skipping repeated vision-tower
  encodes. Falls back to full clear/prefill on any mismatch/failure; state is
  invalidated on token-cache resets, text/continue/prewarm turns, projector
  changes, and failed turns. (Self-review fix included in this build: the
  previous chunk layout is detached before invalidation so reuse actually
  fires, and the C suffix eval no longer aliases value/inout position.)
- **Staged-folder identity**: lossy basename candidates (`HFModels/<name>`,
  `LLMModels/<name>`, `FastVLMModels/<name>`) verify the folder's `.repoID`
  sidecar against the requested repository.
- **Native LES runtime rebuilt** (`llama.xcframework`):
  `create_packed_carrier` ignores repacking buffer-type overrides (`REPACK`),
  eager mmap prefetch is disabled only for expert-routed (`_exps`) overrides,
  and `build_qwen4_runtime.sh --check` verifies all 5 stamped patch hashes.
- **Release tooling / UI**: `build_appstore.sh` refuses a dirty git work tree
  and writes `source-commit.txt`; brand SVG assets gain an intent validator
  (`scripts/verify_brand_assets.py`); drawer initial sync uses an explicit
  first-sync flag; optional README/LICENSE downloader rules count present docs
  in totals; QA/NativeUI review host inputs repaired (missing AnswerComponents,
  AnswerComponentCards, ModelStoragePaths and review stubs).
- **Tests**: multimodal fit decisions, multimodal prefix matcher, marker-prep
  edge cases, capability-tier parsing/order, staged-folder identity, optional
  downloader docs; 29 brand icons validated.

## Verification

- Preflight: `validate_open_source.sh` (1,596 keys, 14 languages; brand assets
  29 OK), `verify_appstore.py --source`, `scripts/tests` 39/39,
  `VoiceAgentOrb` 25/25, `xcodegen generate` + `pod install` (Podfile.lock
  unchanged, onnxruntime 1.24.2), `build_qwen4_runtime.sh --check`.
- Compile gate (`build-for-testing`, generic iOS): TEST BUILD SUCCEEDED.
- OnDeviceUI package tests on iOS 27.2 simulator: 26 tests in 2 suites passed.
- Export: `build_appstore.sh --enable-pcc --qwen4 PUH4GMFV56` (Xcode 27.3
  `27C47`, API-key signing) → ARCHIVE + EXPORT SUCCEEDED, `exit=0`.
- IPA audit vs `2.6.4-147`:
  - `verify_appstore.py --distribution --expected-version 2.6.4 --expected-build 148 --expected-xcode-build 27C47` passed.
  - Entitlements byte-identical for `TokenAI`, `TokenAIDownloads`, `TokenAIShare`
    (`private-cloud-compute`, `increased-memory-limit`,
    `extended-virtual-addressing`, `beta-reports-active`, app group,
    `get-task-allow=false`).
  - All three bundles report `2.6.4 (148)`, `MinimumOSVersion 27.0`,
    `ITSAppUsesNonExemptEncryption=false`, no `LSSupportsGameMode`,
    `PrivacyInfo.xcprivacy` present, `BundledVLM` absent, llama framework
    present; new flow strings present in binary (`GGUF multimodal prefix
    reuse` ×2, `GGUF assistant vision attached at send time` ×1).
- TestFlight:
  - Build ID `7b11a264-abce-4c73-a61a-11d31d23ad81`, `processingState=VALID`,
    `internalBuildState=IN_BETA_TESTING`, `externalBuildState=READY_FOR_BETA_SUBMISSION`.
  - Localized "What to Test" notes attached and read-back exact across all
    15/15 live locales (`ar-SA`, `de-DE`, `el`, `en-US`, `es-ES`, `fr-FR`,
    `hi`, `it`, `ja`, `ko`, `pt-PT`, `ro`, `ru`, `tr`, `zh-Hans`).
- Known pre-existing simulator QA assertions (drawer row height 52.67 vs 52 pt;
  synthetic edge-pan opening; one download pause/resume test) remain unchanged
  from 147 and need a physical-device pass.

## Artifact

- IPA: `build/appstore/2.6.4-148/export/TokenAI.ipa` (`98,642,691` bytes)
- SHA-256: `648bcef2e22f1f12a9fd4c6860d7b4cccd14c2c99f5927873518d240269fbc39`
- Source commit: `3200a324399fef4db1aef89d4e77a1069adff55e`
- Upload receipt: `upload-receipt.json`
- TestFlight notes: `testflight-notes-en-US.txt`, `release-metadata.json` (15 locales)
