# TokenAI 2.6.4 (158) — Metal 4 tensor16 & fast penalties

TestFlight build `158` for version `2.6.4` (`VALID`), with `en-US` TestFlight "What to Test" notes updated. Source commit: `339d887a6a2c64d452a1443e0d6ff60b89401f68`.

Not attached to App Store version `2.6.4` or submitted for App Review.

## What changed on top of 157

- **Metal 4 few-row `tensor16` matmul kernels (`Patches/llama.cpp-b13145-metal4-tensor16-fast-penalties.patch`):** Parameterized `kernel_mul_mm_tensor` on `NRB_VAL` (default `128`, fixing dependent `.template` lookup for Metal 4), instantiated 11 `NRB=16, NRA=64` kernels (`f32`, `f16`, guarded `bf16`, `q4_0`, `q4_1`, `q5_0`, `q5_1`, `q8_0`, `q4_K`, `q5_K`, `q6_K`), and routed `ne11 = 4..16` (excluding `GGML_PREC_F32` and `GGML_PREC_BF16`, respecting `GGML_METAL_TENSOR16_DISABLE`) onto Metal 4 Neural Accelerators before `mul_mv_mma`. Zero code or shaders copied from `lfm3-metal`.
- **Direct-indexed `O(|token_count|)` repetition-penalty fast path (`src/llama-sampler.cpp`):** Returns early when `token_count` is empty; when `cur_p` is unsorted and direct-indexed by token ID, validates every entry read-only and updates only those `<= penalty_last_n` slots instead of probing `unordered_map` across all `128,000` vocab entries (safe fallback if any slot mismatches).
- **Metal 4 detection shim & dynamic draft width (`Patches/llama.cpp-b13145-tokai-spec-shim.patch`, `LlamaCppBridge.swift`):** Added `tokai_spec_has_metal4_tensor(void)` mirroring `ggml_metal_has_tensor` + `GGML_METAL_TENSOR16_DISABLE` with ARC/MRC-safe release. `defaultDFlash2DraftMax` selects `15` (`n_rs_seq=16`) on Metal 4 Apple 10+ devices and keeps `7` on pre-Metal-4 iPhones; breadcrumb logs `metal4Tensor=`.
- **Separated GPU verify vs CPU sample timing (`LlamaCppBridge.swift`):** Added `llama_synchronize(c)` inside `verifySec` after a successful `llama_decode` in `decodeWithDFlash2` so `verify=` reports GPU verify time and `sample=` reports pure CPU sampling/rejection time.
- **`thermal: fair` system-prompt prewarm for `.standard` models (`CodingAssistantService.swift`, `LFM3CatalogTests.swift`):** Added `thermalAllowsGGUFSystemPrewarm(profile:thermalState:)` allowing `.fair` for `.standard` only while keeping `.nominal`-only for `.qwen4` / `.minicpm5` and blocking `.serious` / `.critical` / low-power mode; added unit test `test_ggufSystemPrewarmThermalPolicyAllowsFairOnlyForStandard()`.
- **Runtime check script (`scripts/build_qwen4_runtime.sh`):** Wired `tensor16_patch` into patch checks, provenance stamping, and artifact verification (using `LC_ALL=C grep -aq` to avoid `SIGPIPE` under `pipefail`). Removed 3 duplicate `GGML_TYPE_PTQ1_0` hunks from the mirrored patch after rebuilding and verified all 6 patches apply sequentially against the upstream b13145 tarball.

## Verification

- `xcrun -sdk iphoneos metal -mtargetos=ios26.0 -std=metal4.0` pre-compile of `mul_mm_tensor.metal` — `METAL4_TENSOR16_COMPILED_OK`.
- Host C++ equivalence test for `llama_sampler_penalties_apply` fast vs slow path — `PENALTIES_FAST_PATH_EQUIVALENCE_OK`.
- `./scripts/build_qwen4_runtime.sh` (ios-sim, ios-device, Mac Catalyst) and `--check` — passed; confirmed `_tokai_spec_has_metal4_tensor` and embedded `kernel_mul_mm_tensor16_q4_0_f32` / `kernel_mul_mm_tensor16_q6_K_f32`.
- Sequential `git apply` of all 6 patches against `build/qwen4-port/cache/llama.cpp-efa8709c5421c9c9303aeab8e3a30efa5534c118.tar.gz` — `OK` on all 6.
- `xcodebuild -workspace TokenAI.xcworkspace -scheme TokenAI -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build-for-testing` — `** TEST BUILD SUCCEEDED **`.
- `python3 scripts/verify_appstore.py --source` — passed.
- `./scripts/validate_open_source.sh` — passed (1,596 keys, 14 languages; 29 brand icons; repo hygiene).
- `swift test --package-path Packages/VoiceAgentOrb` — passed.
- `./scripts/test_minicpm_v47.sh`, `--lfm3-experimental`, `--lfm3-omni` — 91/91 passed in each mode.
- Signed export: `ONDEVICE_APPSTORE_XCODE_BUILD=27C47 ./scripts/build_appstore.sh --enable-pcc --qwen4 PUH4GMFV56` — `verify_appstore.py --app`, `verify_foundationmodels_symbols.sh` (176 symbols, 0 missing/deprecated), and `verify_appstore.py --distribution` passed.
- App Store Connect:
  - Build ID `7de33fd7-14d4-4733-89e3-ec87d9da9b6a`, `processingState=VALID`, `expired=false`, `usesNonExemptEncryption=false`, `appStoreVersion=null`.
  - `en-US` TestFlight "What to Test" notes updated (`betaBuildLocalizations` ID `f3102669-b0aa-478a-8631-2754f1c55c55`).

## Artifact

- IPA: `build/appstore/2.6.4-158/export/TokenAI.ipa` (`101,136,102` bytes)
- SHA-256: `80661771f369b678325277b3ae8d46a5c895e3b0156a7cbfda091706ab224870`
- Source commit: `339d887a6a2c64d452a1443e0d6ff60b89401f68`
- Upload receipt: `upload-receipt.json`
- TestFlight notes: `testflight-notes-en-US.txt`
