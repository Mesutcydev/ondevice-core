# TokenAI 2.6.2 (143) — Faster model preparation on top of 142

Build 143 of the 2.6.2 train. Initially validated via TestFlight and submitted
to App Store Review for iOS version 2.6.2.

## What changed on top of 142

Native runtime (`llama.xcframework`, rebuilt with `scripts/build_qwen4_runtime.sh`):
- Disabled blanket file-wide `POSIX_MADV_WILLNEED` during `ml.init_mappings`
  for hybrid MoE (`has_tensor_overrides()`) and LES (`moe_packed != nullptr`)
  loads so multi-GB CPU-offloaded routed experts and unused MTP tensors are not
  faulted synchronously from flash at load time (preserving `POSIX_MADV_RANDOM`
  on lazy PLE ranges). Mac 6-shard Qwen4 LES benchmark: `load_tensors` mmap
  stall 2.33 s → <0.1 s, `load time` 4.93 s → 2.43 s, first-token eval
  706 ms → 518 ms.

App:
- `LlamaCppBridge.decodesOneToken`: reduced Metal residency warm-up probe from
  two full decodes to one decode + `llama_synchronize` with native error
  capture (`resetMoETelemetry: false`).
- `LlamaCppBridge.init`: split `loadModel` from `createContext` so context
  fallback retries (shedding MoE cache, Q8 KV, ubatch, or context growth) reuse
  the loaded `llama_model` instead of reloading 21–44 GB from storage; cached
  `kvBytesPerToken` once per load; accepted pre-probed `primaryArchitecture`.
- `CodingAssistantService`: moved pre-load GGUF header inspection off MainActor
  into a single detached pass, gated `LESLayoutProbe` to Qwen4/MiniCPM5, and
  tightened `performUnloadCleanup` stabilization polling from 200 ms to 100 ms.

## Verification

- `build_qwen4_runtime.sh` + `--check` (all 3 slices rebuilt, 5 patches verified).
- Compile gate (`build-for-testing`, generic iOS): PASS.
- `validate_open_source.sh` (1,596 keys, 14 languages), `verify_appstore.py --source`,
  `scripts/tests` (39/39), `VoiceAgentOrb` (25/25): all green.
- Export: `build_appstore.sh --enable-pcc --qwen4 PUH4GMFV56` (Xcode 27.2 `27B52`,
  API-key signing); resource, FoundationModels symbol (176/0 deprecated), and
  signed distribution gates all passed.
- Exported IPA read-back: `2.6.2` / `143`, no `LSSupportsGameMode`, no `BundledVLM`,
  entitlements intact (`increased-memory-limit`, `extended-virtual-addressing`,
  `private-cloud-compute`, `group.com.token.TokenAI`, `get-task-allow=false`).
- ASC upload + 15-locale TestFlight What to Test notes: `VALID`, 15/15 locales
  attached and verified non-empty.
- App Store metadata (`2.6.2`, version `57eae280-b497-4759-9ff2-0f55b5fcb1d4`):
  updated and read-back verified `whatsNew` and `promotionalText` across all 11
  live locales (`ar-SA`, `de-DE`, `el`, `en-US`, `es-ES`, `hi`, `ja`, `pt-PT`,
  `ro`, `ru`, `tr`; 0 mismatches).
- App Store submission: attached build `143` (`60a987c3-924d-4fd1-9a38-5382ffbcf79d`),
  `asc validate` passed (0 errors, 0 blocking; 1 known `APP_IPHONE_DUO` display-type
  warning; manual release), submitted `f2ad78bf-dde8-45a7-ac0f-6df108919eb0` on
  `2026-12-13T11:46:34.558Z`, verified `WAITING_FOR_REVIEW` (0 blockers).

## Artifact

- IPA: `build/appstore/2.6.2-143/export/TokenAI.ipa` (`98,331,028` bytes)
- SHA-256: `c15262fd0d19a1b1ea449c86db91d6602188ab97e66bac8afba610f08f25386a`
- Upload: see `upload-receipt.json`.
