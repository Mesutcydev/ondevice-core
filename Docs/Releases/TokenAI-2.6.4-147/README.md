# TokenAI 2.6.4 (147) — Capability-first vision routing

Build 147 opens the `2.6.4` train (`2.6.3` is already live on the App Store as `READY_FOR_DISTRIBUTION`).

## What changed on top of 2.6.3 (146)

- **Capability-first vision routing (`AssistantVisionPolicy`)**:
  - Vision-capable GGUF models (`MiniCPM-V 4.7`, `LFM3-VL`, `LFM3-Omni`, `Gemma 3`, and imported GGUF+`mmproj` bundles) now process chat images natively via on-demand `mtmd` projector loading (`LlamaCppBridge.generateMultimodal`) with live memory gating and immediate projector teardown before token decode, instead of unloading or delegating to SmolVLM2.
  - Dual-role MLX vision models (`Qwen3.5`, `Ternary Bonsai 2`, etc.) wait for Metal memory reclaim and promote directly to native shared vision when attaching photos, falling back cleanly to bounded text chat if shared VLM load fails.
  - Chat image grounding for text-only models and Lens auto-fallbacks prioritize the active vision model, an explicit Lens selection, or the strongest installed fitting VLM before falling back to SmolVLM2.
  - Improved discovery for imported GGUF+`mmproj` pairs (`InstalledModelRegistry` `.vision` capability tagging) and Hub-cached / `HFModels` / `LLMModels` VLM directories.
- **Test coverage**: expanded `AssistantVisionPolicyTests` to 18 tests; 265/265 on-device iOS unit tests passed on iPhone 18 Pro Max.

## Verification

- `validate_open_source.sh` (1,596 keys, 14 languages), `verify_appstore.py --source`, `build_qwen4_runtime.sh --check`, `scripts/tests` (39/39), `VoiceAgentOrb` (25/25): all green.
- Export: `build_appstore.sh --enable-pcc --qwen4 PUH4GMFV56` (Xcode 27.3 `27C47`, API-key signing); resource, catalog (`all 36 packs verified downloadable`), FoundationModels symbol (`176` imported / `0` deprecated), and signed distribution gates all passed.
- Exported IPA audit vs `2.6.3 (146)`:
  - Exact 526/526 file inventory parity (only the 3 regenerated target `.symbols` UUIDs changed; zero missing items).
  - All 3 targets (`TokenAI`, `TokenAIShare`, `TokenAIDownloads`) stamped `2.6.4 (147)`, `MinimumOSVersion=27.0`, `ITSAppUsesNonExemptEncryption=false`, no `LSSupportsGameMode`, `PrivacyInfo.xcprivacy` present in each bundle.
  - Frameworks (`llama.framework` with `qwen4`/`ptq1_0`/`lfm2`/`mtmd`, `ODMiniCPM.framework`, `whisper.framework`), 5 `.dSYM` bundles, Core ML Silero VAD (`silero_vad.mlmodelc`), `OnDeviceUI` brand assets, `Assets.car`, `AuditedModelRevisions.json`, `THIRD-PARTY-NOTICES.txt`, `LICENSES/` (152 files), and 15 `.lproj` localizations all verified present.
  - `codesign --verify --deep --strict`: passed (`rc=0`); entitlements intact (`increased-memory-limit`, `extended-virtual-addressing`, `private-cloud-compute`, `beta-reports-active`, `group.com.token.TokenAI`, `get-task-allow=false`).
- TestFlight upload & notes:
  - Build ID `b49f0e9a-6c5a-4786-82ea-e5129111334f`, `processingState=VALID`, `internalBuildState=IN_BETA_TESTING`, `externalBuildState=READY_FOR_BETA_SUBMISSION`.
  - Localized "What to Test" notes attached and read-back verified across all 15/15 live locales (`ar-SA`, `de-DE`, `el`, `en-US`, `es-ES`, `fr-FR`, `hi`, `it`, `ja`, `ko`, `pt-PT`, `ro`, `ru`, `tr`, `zh-Hans`).

## Artifact

- IPA: `build/appstore/2.6.4-147/export/TokenAI.ipa` (`98,611,860` bytes)
- SHA-256: `123bde86a304cc3f77808c926111587a40054cf1981877cc965d90a285482f04`
- Upload receipt: `upload-receipt.json`
