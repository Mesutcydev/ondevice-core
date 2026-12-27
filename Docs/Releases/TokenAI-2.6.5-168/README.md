# TokenAI 2.6.5 (168) — Scan Files Folder Import & Full-App Audit Hardening

TestFlight build `168` for version `2.6.5` (`VALID`, `IN_BETA_TESTING`, `exempt`, **uploaded only — not attached or submitted**). App Store version `2.6.5` (`ded0bc91-57b5-438d-b0f5-147d3e279cf3`) remains `WAITING_FOR_REVIEW` with build `164` (`6585608d-0a99-402b-bb11-73d86d8c64a9`, submission `2b4a9a08-a7bd-4aa8-a7a9-6f6d546b5266`). Source commit: `4639abf`.

## What changed on top of 2.6.5 (167)

- **Scan Files folder** — new row under Models → On device (`models.scanFiles`) plus `ODAction.scanLocalModels` / `ODStore.modelScanInProgress` in OnDeviceUI. `LocalModelImportService.scanFilesFolder()` finds models copied into the app's Files folder: loose `.gguf` files, complete split GGUF shard sets, `.aimodel`/`.aimodelc` packs, nested model folders (up to 2 levels, symlinks skipped) and `Documents/Inbox` items. `ModelDownloadCenter.rescanLocalStorage()` also adopts loose artifacts in `HFModels/`, `LLMModels/` and `GGUFModels/`. Incomplete files are reported, not imported. Strings localized in all 14 languages; `Import model` and `Downloads` kept side by side; scanning does not interrupt a voice session.
- **Full-app audit hardening** (no inference runtime or model-loading changes):
  - Mac bridge: strict private/loopback/link-local/`.local` host validation with `inet_pton` and `URLComponents`; ephemeral, non-redirecting, byte-bounded sessions; AWDL peer-to-peer opt-in now defaults to **off**; per-host connection caps and pre-auth body limits in `BridgeServer`.
  - MCP: `MCPValidation.validatedOAuthURL` / `issuersMatch` enforce same-origin `resource_metadata`, block SSRF and private addresses, ephemeral browser session; bounded streaming in `MCPTransport`/`LocalMCPClient`; approval-sheet sequencing.
  - Age assurance fails closed in regulated regions (`DeclaredAgeRangeService`/`AgeAssuranceManager`); under-13 gate extended to deep links, `QuickAskIOSLocalLLMIntent` and Share Extension imports.
  - Privacy & wipe: `WebActivityLogger`/`WebToolService` strip URL queries and userinfo; expanded `PIIRedactor` + redacting `Diagnostics`/`CrashReporter`; `WipeAllDataService` now clears bridge pairing, `BridgeIdentity`, Local API keys, UserDefaults, `Recovery/`, `tmp/`, checklists, macros, quality eval; hashed Keychain accounts in `BridgePairingStore`; `KeychainStore` tightens to `WhenUnlockedThisDeviceOnly` with full-service wipe.
  - Camera/voice: lock-guarded one-shot capture continuations, `AVCaptureSession` interruption observers, orientation cached off-main; `AudioTranscriptionService` resume-once, `VoiceConversationService` `.failed` cleanup, `AudioPlaybackService` `mediaServicesWereReset`/watchdog/zero-copy metering, `VoiceAudioSessionManager` ref-counted leases; `CADisplayLink` weak proxy + GPU/Reduce Motion fixes in `VoiceDisplayLink`/`VoiceActivityOrb`/`VoiceAgentOrb`.
  - Data: `ConversationStore` writes off the main actor with `writeLock`, size-bounded backup import, backup exclusion, tool messages excluded from Markdown export; `FileAttachmentService` UTF-8-safe truncation + `fileSizeKey`; RAG chunker progress guard and 600k-char import cap; locked token accumulators in `MacroChain`/`ConversationTitler`/`CompareView`/`CodeModeController`/`ModelQualityEval`.
  - Coding workspaces/GitHub: `RepositorySecretScanner` catches unquoted secrets and more token prefixes; lossy UTF-8 scan, commit/PR scanning, locked `stageWorkspaceFile`; `CodingWorkspaceController` conflict/checkpoint/preview fixes; `AssistantOutputSanitizer`/`AssistantToolCallParser`/`StudioTextBlocks` parsing fixes.
  - UI shell & settings: `pendingSharedImage` consumed in `ContentView`; deep links, `pendingMCPPairing`, `LocalAPIManager`, `BridgeManager` gated on legal/onboarding/under-13; 13 dead settings removed; Thinking toggle unified via `ODBridge.setThinkingEnabled`; Whisper STT fallback; Voice Library filter reset; `ODModel.isDownloadFailed`; Traditional Chinese script-sensitive fallback; debounced off-main transcript search.
  - Extensions & packaging: `AppBridge` bounded ImageIO decoding, case-insensitive schemes, legal-gate deferral; Share Extension file-backed downsampling with 512 KB text cap and staged-file cleanup; `DownloadLiveActivity` serialized start/end + orphan sweep; `DownloadActivityExtension` universal (`TARGETED_DEVICE_FAMILY: "1,2"`); `EntitlementsProbe` Mach-O endianness/slice fixes; per-`.appex` entitlement signing in the sideload packagers.

## Verification

- **Repository gates:** `python3 scripts/validate_localizations.py` (`1740` keys, 14 languages), `./scripts/validate_open_source.sh` (localization, 29 brand icons, versions/SBOM, secret scan, script syntax), `scripts/verify_appstore.py --source` all passed.
- **Archive & export (`Xcode 27.3 / 27C47`, `scripts/build_appstore.sh --enable-pcc --qwen4 PUH4GMFV56`):** `verify_appstore.py --app`, `verify_foundationmodels_symbols.sh` (176 symbols, 0 missing/deprecated), distribution verifier passed.
- **Entitlement & binary gate (exported IPA vs 167 IPA):** `codesign -d --entitlements` byte-identical for `TokenAI.app`, `TokenAIDownloads.appex` and `TokenAIShare.appex`; `LSSupportsGameMode` absent; `BundledVLM/` absent; `CFBundleShortVersionString` / `CFBundleVersion` = `2.6.5` / `168`; binary contains `Scan Files folder` / `models.scanFiles` / `scanLocalModels`.
- **App Store Connect (uploaded only — not attached, not submitted):** build ID `86d7ccc5-8726-4326-8051-cbea35282d4e` (`VALID`, `IN_BETA_TESTING`, `READY_FOR_BETA_SUBMISSION`, `usesNonExemptEncryption = false`, `minOsVersion = 27.0`). TestFlight What to Test set and verified for all 15 locales (0 empty).

## Artifact

- IPA: `build/appstore/2.6.5-168/export/TokenAI.ipa` (`102,284,172` bytes)
- SHA-256: `7bbe8034d92e1fb289004731fc41b936836ceeb314c696ba8a83a1c5bbeb343c`
- Upload receipt: `build/appstore/2.6.5-168/upload-receipt.json`
