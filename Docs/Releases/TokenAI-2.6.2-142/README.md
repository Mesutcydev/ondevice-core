# TokenAI 2.6.2 (142) — LES hybrid CPU offload & audit fixes on top of 141

Build 142 of the 2.6.2 train. Release type: TestFlight (internal validation).
Do NOT attach this build to the 2.6.2 App Store version or submit it until the
LES phone validation and the on-device unit suite pass. (And do NOT submit the
older build 137 still attached to 2.6.2.)

## What changed on top of 141

Native runtime (`llama.xcframework`, rebuilt with `scripts/build_qwen4_runtime.sh`):
- `create_packed_carrier` now honors `tensor_buft_overrides` (matching logical
  expert tensor names such as `blk.N.ffn_*_exps.weight` as well as carrier
  names) with plain CPU placement so hybrid MoE keeps all 18.1 GB of LES
  expert carriers paged on CPU instead of pinning them in Metal.
- Per-file LES prefetch limits (`moe_packed_begin_per_file`) bound prefetch
  independently per shard so non-carrier shards (such as the Q8_0 trunk) keep
  eager prefetch.
- Split shards `1..N-1` now enforce `les.moe.requires` and layout-kind parity;
  `llama_moe_experts_geometry_from_file` mirrors `from_layout` checks; zero-init
  `user_scale_meta`; guarded carrier-size overflow and overlapping family ranges;
  clamped dormant `tokai_spec_draft` output length to `n_max`.
- `scripts/build_qwen4_runtime.sh` records `les_patch_sha256` in
  `runtime-version.json` and checks `$les_patch` presence.

App:
- MoE cache telemetry (`LlamaCppBridge` + `CodingAssistantService`): captures
  `llama_moe_cache:`, `moe_cache_reader:`, and `impl:` MoE cache lines with a
  zero-allocation C-prefix check and flushes teardown stats on unload.
- Runtime details sheet & live metrics: resets `liveMoECache*` / `liveAvailableBytes`
  on unload and load failure, populates live headroom on non-GGUF loads, scopes
  Expert cache controls to MoE GGUFs, and shows `Off (LES paged)` with LES-accurate
  footer text for LES models.
- Hybrid Metal trunk estimate: 3.7 GB for Qwen4 NVFP4 Q8_0 trunk (and 7.2 GB for
  UD-Q4_K_XL) instead of 2.5 GB.
- `LESLayoutProbe`: fixed `< 4096`-byte GGUF handling, enforced string KV type,
  and skipped string values / vocab arrays without heap allocations.
- `ModelDownloadCenter.reconciledDestination(for:)`: preserves isolated
  `storageDirectoryName` folders across container moves; added `longDescription`
  for both NVFP4 presets.
- `SystemSnapshot.admissionCeiling`: uses `MemoryAdvisor.clampedProcessCeiling`
  so 8 GB iPhones, 12 GB iPhones, and Macs report the real ceiling.
- Updated `THIRD_PARTY_NOTICES.md` (`b50fdb3f`, LES shards, `tc-mb/llama.cpp-omni`
  graft, vendored libraries), stale `BundledVLM` copy in `VLMCapabilities.swift`,
  and pinned `scripts/fetch_bundled_vlm.sh` to `ccd7aae5`.

## Verification

- Pristine b13145 forward apply + build-tree reverse apply for all 5 patches: PASS.
- macOS Qwen4 LES 6-shard hybrid offload (`-ngl 999 -ot '\.ffn_.*_exps\.=CPU'`):
  `MTL0_Mapped = 2,411.29 MiB`, LES carriers in `CPU_Mapped` (`17,280 MiB`),
  generated `"The capital of France is Paris."` in 13 s (2.55 tok/s).
- Compile gate (`build-for-testing`, generic iOS): PASS (zero new warnings).
- `validate_open_source.sh` (1,596 keys, 14 languages), `verify_appstore.py --source`,
  `scripts/tests` (39/39), `VoiceAgentOrb` (25/25): all green.
- Export: `build_appstore.sh --enable-pcc --qwen4 PUH4GMFV56` (Xcode 27.2 `27B52`,
  API-key signing); resource, FoundationModels symbol, and signed distribution
  gates all passed.
- Exported IPA read-back: `2.6.2` / `142`, no `LSSupportsGameMode`, no `BundledVLM`,
  hardened loader strings present in `Frameworks/llama.framework/llama`,
  entitlements intact (`increased-memory-limit`, `extended-virtual-addressing`,
  `private-cloud-compute`, `group.com.token.TokenAI`, `get-task-allow=false`).
- ASC upload + 15-locale TestFlight What to Test notes: `VALID`, 15/15 locales
  attached and verified non-empty.

## Not done (needs the phone)

- On-device unit suite (`xcodebuild test`), including the 5 new tests in
  `Qwen4SupportTests`.
- 12 GB iPhone LES validation (pre-stage, load, verify `MTL0_Mapped` stays at
  trunk size, compare tok/s).

## Artifact

- IPA: `build/appstore/2.6.2-142/export/TokenAI.ipa` (`98,329,539` bytes)
- SHA-256: `612d26a0269aa2f0fe8a1386d86dd55add75f7cec368dc5cd7bdddd388e6aeca`
- Upload: see `upload-receipt.json`.
