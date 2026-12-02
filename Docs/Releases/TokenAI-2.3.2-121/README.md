# Token AI 2.3.2 (121) — security, runtime, API, and iOS 27 audit fixes

Build **2.3.2 (121)** was uploaded to App Store Connect on 2026-12-02 and
reported **VALID** (build `33356223-d100-46eb-8a00-09e2f46e67b4`), with `en-US`
TestFlight "What to Test" notes attached. It is not attached to an App Store
version and nothing was submitted for review.

## Why 2.3.2

App Store version 2.3.1 (build 120) is `READY_FOR_DISTRIBUTION`, so the 2.3.1
train is closed; the next TestFlight upload requires a new marketing version.

## What changed

- **Runtime & memory safety:**
  - Fixed MLX mid-generation memory-warning deadlock on `MLXGenerationGate` (`CodingAssistantService`).
  - Fixed GGUF prefix-cache exact/prefix-match bug holding back the final prompt token (`GGUFPrefixCache.reuseOffset`).
  - Fixed unsynchronized `cachedSequence` data race during cancellation (`LlamaCppVLM`), grown GGUF context init fallback, oversized token piece decoding, `describe()` context bounds, EXIF orientation flattening, and `kvBytesPerToken` GGUF array/scalar typing.
  - Wrapped `Edge0RuntimeBackend` load/generate in `MLXGenerationGate.shared.run` and awaited `generationTask` before teardown.
  - Fixed `OmniVideoClip.monoPCM` 0-byte unwrap / unaligned-length buffer overflow and drained LFM3-Omni work in `LlamaCppVLMService` unload/cancel paths.
  - Fixed `MemoryPressureCoordinator.handleCritical()` async bounded cache clear before headroom check, missing thermal/cooldown guards (`LlamaCppVLMService.switchTo`, `loadSelectedEdge0`, `ggufThermalTask`), `WhisperRuntime` serialization + safety/foreground gates + `AVAudioConverter` reuse, `VoiceService` audio-session deactivation, `OnDeviceEmbedder` vector-space consistency, `KnowledgeBaseService` off-MainActor load/UTF-16 chunking/PDF caps, `MiniCPMV47StreamingVLM` UTF-8 streaming, and `LifecycleController` `CrashReporter.markRunning()` + `BridgeManager.stop()`.
- **Security, privacy, downloads & Local API:**
  - Fixed path traversal sanitization in `LocalModelImportService`.
  - Fixed OpenAI tool-call SSE streaming terminating on first delta (`sendFinal` → `send`) and mid-stream API error reporting in `LocalAPIServer`, plus chunked-request / HTTP parser hardening.
  - Added redirect validation and response size cap to `WebSearchService`, full RFC 6890 / IPv6 / NAT64 `inet_pton` checks to `URLSafetyValidator`, and a 5-hop cap to `WebPageFetchService`.
  - Completed `WipeAllDataService.wipeAll()` to clear web activity history, diagnostics (including `diagnostics.1.log`), and rotate/stop `LocalAPIManager`.
  - Migrated `ConversationStore` from `Documents/conversations.json` to `Application Support/Conversations/conversations.json` (with automatic migration) so `UIFileSharingEnabled` does not expose private chats in Files.
  - Hardened `BridgeServer`, `BridgeManager`, `BridgeAgentClient`, `BridgeAgentMode`, `HFModelDownloadManager`, `BackgroundDownloadCoordinator`, and `ToolRunner`.
- **UI, UX & iOS 27 updates:**
  - Fixed Voice early-dismiss mic leak during `.preparing`, voice-interruption gating on Continue/Regenerate/Quick Actions, leading `ODKeyboardDismissKey` across Models/Voices/Image Studio/Code/Classifiers, Device storage parity, Lens/API visibility gating, 44 pt hit targets, Reduce Motion consistency, and off-MainActor Classifier file/thumbnail loading.
  - Adopted iOS 27 `alert(_:item:)` / `confirmationDialog(_:item:)`, `.swipeActionsContainer()` swipe-to-pin on Chats, and SDK 27 `@State` cleanup (`HFTokenSheet`).
- **Build & CI:**
  - Disabled `ENABLE_TESTABILITY` in Release (reducing IPA size from 98.7 MB to 86.3 MB), scoped script sandboxing opt-out to `IOSLocalLLM`, added safe Clang security analyzer flags, pinned `swift-transformers-mlx` to `0.2.0`, fixed `source-release.yml` version parsing, guarded destructive `WipeKeychainTests` / isolated `StoredConversationTests`, and refreshed `SBOM.spdx.json` / docs.

## Checked before upload

- `scripts/validate_open_source.sh`
- `scripts/verify_appstore.py --source`
- `swift test --package-path Packages/VoiceAgentOrb` (25 tests, 0 failures)
- `python3 -m unittest discover -s scripts/tests` (37 tests, 0 failures)
- All 7 portable host suites (`test_studio_policies.sh`, `test_memory_budgets.sh`, `test_quantization_policies.sh`, `test_hf_download_cleanup.sh`, `test_portable_classifiers.sh`, `test_edge0_diagnostic_cleanup.sh`, `test_minicpm_v47.sh`), 0 failures
- Full iOS `build-for-testing` compile gate (`TokenAI` + `IOSLocalLLMTests` + extensions, Omni + Bonsai 2.5 flags)
- `scripts/verify_appstore.py` on the Release archive (`resources only`) and signed exported IPA (`signed distribution`, `2.3.2 (121)`, Xcode `27B52`), plus `scripts/verify_foundationmodels_symbols.sh` (176 symbols, 0 deprecated/missing)

## Build configuration

- Runtime: `build/LFM3OmniPrismNative` (`llama.cpp` b11960 + PTQ1_0 patch, PrismML kernels)
- Swift conditions: `LFM3_EXPERIMENTAL`, `LFM3_OMNI`, `BONSAI25_PTQ1`
- Exported with `ExportOptions-manual.plist` (App Store distribution profiles + local Apple Distribution cert)
- IPA size: `86,286,835` bytes (`82 MB`)
- IPA SHA-256: `ec423868ad9aa4703f5ef1ebce167a1654d0bdff6b276bd840eb5dae39fa0461`
