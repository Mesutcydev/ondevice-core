# TokenAI 2.6.1 (135) — TestFlight crash-fix release

## Changes

Crash fix only, no feature changes. Fixes TestFlight 2.6.1 (134) SIGABRT on
iPhone (iPhone19,3, iOS 27.3) during GGUF model loading of Qwen4/MiniCPM MoE
models:

- Incident 88839310-92F5-4707-B041-4075E624AF0F: `EXC_CRASH (SIGABRT)` on the
  load thread while freeing a hybrid-MoE context after the Metal residency
  probe (`LlamaCppVLM.decodesOneToken`) failed. The dying Metal command buffer
  never signaled the MoE cache reader's busy slot events, so
  `~llama_moe_cache → moe_cache_reader::reset → ggml_backend_event_synchronize`
  timed out after 60 s and `ggml_metal_device_event_synchronize`
  (ggml-metal-device.m) called `GGML_ABORT`.
- Fix: the Metal device-event wait timeout is now a `GGML_LOG_ERROR` and
  returns; the app's load ladder (shed MoE cache → Q8 KV → batch → growth →
  hybrid → CPU) completes and the next decode surfaces the failure as a
  catchable error.
- Delivered as `Patches/llama.cpp-b13145-metal-event-timeout.patch`, wired into
  `scripts/build_qwen4_runtime.sh` (apply + `--check` + runtime-version.json),
  and a rebuild of `build/Qwen4PrismNative/llama.xcframework` (device,
  simulator, Catalyst slices).

## Build metadata

- Version/build: 2.6.1 (135), Xcode 27.2 (27B52), `--enable-pcc --qwen4`
- ASC app id 6774354746, build id `1ab0716d-241d-4742-a8da-9dd07b465bfe`
- IPA: `export/TokenAI.ipa`, 98,006,332 bytes,
  SHA-256 `751930ffa909491417e74abe23b9b5cdbbec61b2c41cb24a0254d7ce32dbbc16`
- `processingState: VALID`, `internalBuildState: IN_BETA_TESTING`
  (external `READY_FOR_BETA_SUBMISSION`, auto-notify enabled)
- App Store submission: build 135 attached to the 2.6.1 version
  (`7d4194a6-28a3-4aa2-840a-4614ed0e45e2`), `asc validate` 0 errors / 0
  blocking, review submission `c53b4ddc-8634-45e6-b23c-5b1134dd8e0a` on
  2026-12-11 — `WAITING_FOR_REVIEW`, `submission.inFlight: true`.

## Checks

- Entitlements byte-identical to the previous shipping IPA (2.6.1-134) for
  `TokenAI`, `TokenAIDownloads.appex`, `TokenAIShare.appex`; PCC entitlement
  present, `get-task-allow: false`, `beta-reports-active: true`.
- `CFBundleShortVersionString` 2.6.1, `CFBundleVersion` 135.
- The exported IPA's `Frameworks/llama.framework/llama` verified by
  disassembly: the event-wait timeout path calls `ggml_log_internal` (level 4)
  and returns; no `ggml_abort` call remains in
  `ggml_metal_device_event_synchronize`.
- Preflight: `validate_open_source.sh`, `verify_appstore.py --source`,
  `scripts/tests` (39 tests), `Packages/VoiceAgentOrb` (25 tests) all passed.
  The VoiceAgentOrb build needed a `.build` cache clear after the Metal
  toolchain cryptex was re-provisioned (stale `OdNwWq` suffix).
- App Store version 2.6.1 was `WAITING_FOR_REVIEW` with build 134 attached;
  only TestFlight What to Test was updated for build 135 (15 locales). No App
  Store localization text was changed and no new version train was created.
- Physical-device acceptance on the exported IPA was not run this round
  (device-only runtime; the app cannot run in a simulator). Report says the
  same device that produced the crash is the acceptance target: install
  build 135, load the large Qwen4/MiniCPM model, confirm the load completes.

## Artifacts

- `testflight-notes-en-US.txt` — What to Test copy (en-US) sent with upload.
- `release-metadata.json` — TestFlight notes for all 15 build locales.
- `upload-receipt.json` — sanitized upload receipt (no credentials).
