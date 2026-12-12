# Token AI 2.6.2 (136) — TestFlight release

## Changes

- **NVFP4 Q8-trunk Qwen4 35B tier (iPhone & Mac)** — new Download Center row
  `qwen4-35b-a3b-nvfp4-q8t`: RadixArk's NVFP4 W4A4 checkpoint (routed experts
  NVFP4 + FP8 per-layer embeddings) with the non-expert trunk requantized to
  Q8_0, so the hybrid Metal + streamed-MoE residency (~4.6 GB, ~3.7 GB Metal
  trunk) fits the 12 GB iPhone budget. Pinned to the coordinated published
  revision `5199bf8c4228cda730d5dc10a5708c53498ecb23` of
  `Hugme06/Qwen4-35B-A3B-NVFP4-GGUF` (6 shards, 43,873,845,440 B).
  Runtime verification: `mul_mat_ext(NVFP4, F32, input_scale)` vs F32
  reference at rel-RMS ≈ 1.01 on CPU and Metal (M4).
- **Three pre-existing iOS 27 Foundation path-form fixes** that broke large
  multi-shard downloads: mixed `/var` vs `/private/var` path comparisons in
  `HFDownloadScope.contains` (this alone rejected every subdirectory-shard
  download at job start) and `ModelStoragePaths.isInside`; plus the sandbox
  symlink-escape walk in `BackgroundDownloadJournal.validate` is now actually
  enforced (it silently passed before the fix).
- 2.6.1 content is included: native iPad support (from 2.6.1 (135)).

## Verification

- Full device regression (iPhone, minus `ModelLoadCoordinatorTests`): **1032
  passed / 4 failed — all 4 pre-existing** with identical signatures
  (CoreAI zoo Julia catalog, Edge0 artifact ordering ×2, LocalAPI chunked
  body).
- Focused suites after the NVFP4 preset: **34/34 pass** (Qwen4SupportTests 21
  incl. `test_qwen4NVFP4Q8TCatalogMetadata` +
  `test_qwen4NVFP4Q8TDownloadWiring`, HFDownloadScope, ModelStoragePaths).
- Release preflights: `validate_open_source.sh` ✓ (2.6.2 across codemeta,
  CITATION, SBOM, CHANGELOG), `verify_appstore.py --source` ✓,
  `scripts/tests` unittest ✓, VoiceAgentOrb 25 tests ✓.
- IPA gate: CFBundleShortVersionString 2.6.2 / CFBundleVersion 136; app
  entitlements verified (`private-cloud-compute`, `increased-memory-limit`,
  `extended-virtual-addressing`, `group.com.token.TokenAI`,
  `beta-reports-active: true`, `get-task-allow: false`); llama.framework
  exports 8 `tokai_spec_*` symbols (MTP shim dormant-safe).

## Build / upload

- Archive: `build/appstore/2.6.2-136/export/TokenAI.ipa`, Xcode 27.2 (27B52),
  variant `--enable-pcc --qwen4`, team PUH4GMFV56.
- First upload attempt (2.6.1 (136)) was rejected by processing: train 2.6.1
  is closed because 2.6.1 (135) is `PENDING_DEVELOPER_RELEASE` (approved,
  awaiting manual release). Marketing version bumped to 2.6.2 and re-shipped;
  2.6.1 (135) remains untouched on ASC.
- Upload committed; buildId `e483befc-bb23-46ed-bfba-009c7a43864a`;
  `processingState: VALID`; `internalBuildState: IN_BETA_TESTING`; TestFlight
  "What to Test" notes attached for all 15 locales (read-back verified, zero
  empty).
- IPA SHA-256: `211cf1b66e5d98224e54e9bb78e25f44727888a6ef8369ea77b2054c31ba6da5`

## App Store track

Not submitted: the 2.6.1 train is `PENDING_DEVELOPER_RELEASE` (approved,
awaiting the developer's manual release). When 2.6.1 is released, a new 2.6.2
App Store version can be created for build 136 and submitted for review. No
App Store metadata was touched in this release.
