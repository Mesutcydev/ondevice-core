# TokenAI 2.6.5 (165) — LFM3 DFlash2 Sampler Alignment, 2×4 Tree Verify & Ceiling Fix

TestFlight/validation build `165` for version `2.6.5` (`VALID`, `exempt`, **uploaded only — not attached or submitted**). App Store version `2.6.5` (`ded0bc91-57b5-438d-b0f5-147d3e279cf3`) remains `WAITING_FOR_REVIEW` with build `164` (`6585608d-0a99-402b-bb11-73d86d8c64a9`, submission ID `2b4a9a08-a7bd-4aa8-a7a9-6f6d546b5266`). Source commit: `a40c8e5`.

## What changed on top of 2.6.5 (164)

- **Sampler-aligned DFlash2 planner & lossless 2×4 tree verification (`Patches/llama.cpp-b13145-tokai-spec-shim.patch`, `Patches/llama.cpp-b13145-qwen4-perf.patch`, `LlamaCppBridge.swift`):**
  - Ported `skip_anchor_logits` into `src/models/dflash2.cpp` to skip dead anchor-row `lm_head` / `top_k` / `selector_hidden` compute.
  - Ported `rs_idx` propagation into `src/llama-memory-recurrent.cpp` (`seq_cp` / `seq_keep`) for safe `2×4` tree verification.
  - Added `-DGGML_METAL_NDEBUG=ON` to `build-xcframework.sh`.
  - Upgraded `tools/mtmd/tokai-spec-shim.{h,mm}` with sampler-aligned DFlash2 planning (`repetitionPenalty` history + in-block tokens, pre-temp `topP`, `temp`), lossless `2×4` two-branch verification (`tokai_spec_draft_dflash2_plan`, `tokai_spec_verify_two_branch`, `tokai_spec_process_rows`), SWA safety guard (`has_swa`), post-`common_speculative_init` `use_dev_features` detection, and `O(V)` min-heap `fast_target_distribution` / fast greedy argmax paths.
  - Enabled `nSeqMax=2`, `kvUnified=true`, `enableFlashAttn=true` on non-MoE LFM3 DFlash2 targets only (keeping `nSeqMax=1`, `kvUnified=false` on hybrid MoE / Qwen4), reordered two-branch rollback (`seq_keep(winner)` → `seq_rm(winner)` → `if winner != 0 { seq_cp(winner, 0); seq_keep(0) }`), added `forkSteps=` telemetry, and restored `llama_synchronize(c)` inside `verifySec`.
  - Rebuilt all 3 `llama.xcframework` slices (`ios-sim`, `ios-device`, `ios-arm64-maccatalyst`).
- **Diagnostics ceiling fix (`SystemSnapshot.swift`):**
  - Switched `hasIncreasedMemoryEntitlement` to `EntitlementsProbe.isBoolEntitled(memoryKey)` so TestFlight/App Store builds without `embedded.mobileprovision` report the true `8.5 GB` ceiling instead of `6.2 GB`.

## Verification

- **Physical `xoxo7` (`iPhone19,3`, 12.15 GB RAM):**
  - **Unit tests:** `IOSLocalLLMTests` + `MLXQuantizationRuntimeTests` (solo): **1,122 / 1,122 passed**, 61 env-gated skipped, **0 failures** (`MLXQuantizationRuntimeTests` hit parallel `Cancelled()` during the full run and passed 3/3 solo).
  - **LFM3-1.7B greedy probe (exact `164` comparison):** **`260.01 tok/s`** (`+4.7%` vs `164`'s `248.38 tok/s`), `avg=6.77`, `steps=13`, `forkSteps=2`, `accepted=75`, `draft=6.2 ms`, `verify=14.9 ms`, `sample=0.4 ms`, `inject=0.2 ms`, `alive=true`.
  - **LFM3-1.7B greedy `quicksort` (`reuseContext=true`, `ctx=4096`):** `146.39 tok/s`, `avg=3.25`, `forkSteps=25/69`, `draft=6.0 ms`, `verify=15.1 ms`, `sample=0.2 ms`, `inject=0.1 ms`, `alive=true`.
  - **LFM3-1.7B real-app sampled (`temp=0.1, topK=50, topP=0.95, repPenalty=1.1, ctx=16384`):**
    - `t1` (`40` tok): `99.45 tok/s` (`avg=2.35`, `draft=6.2`, `verify=15.6`, `sample=0.3`, `inject=0.1`, `alive=true`).
    - `t2` (`288` tok): **`98.18 tok/s`** (`+21%` vs `164`'s `80.95 tok/s`), `avg=2.25`, `forkSteps=3`, `draft=6.3`, `verify=15.8`, `sample=0.3`, `inject=0.1`, `alive=true`.
    - `t3` (`259` tok): `85.06 tok/s`, `avg=2.12`, `draft=6.6`, `verify=16.2`, `sample=0.3`, `inject=0.1`, `alive=true`.
    - `code` (`256` tok): **`115.25 tok/s`**, `avg=2.78`, `draft=6.6`, `verify=16.5`, `sample=0.4`, `inject=0.1`, `alive=true`.
  - **Pack-of-Pups 12 GB stress test (`LFM3 → unload → Pack-of-Pups`, `USE_AUTO=1`, `ctx=8192`, `cacheMB=2048`):** `sec=2.61`, `actualCtx=8192`, `actualCacheMB=2048`, `usesGPU=true`, `dflash2=true`, `q8KV=true`, `after_prewarm=2,695.3 MB (avail=3,960.7 MB)`, `after_turn1=2,690.8 MB (avail=3,965.2 MB)`, `after_turn2=2,686.4 MB (avail=3,969.6 MB)` — zero jetsam, zero leak; `t1=17.39 tok/s (avg=4.80)`, `t2=19.48 tok/s (avg=6.00)`, `hit rate=67.55%`.
- **Source & Hygiene:** `verify_appstore.py --source`, `validate_open_source.sh` (`1,733` keys, `14` languages, `29` icons), and `build_qwen4_runtime.sh --check` passed.
- **Archive & Export (`Xcode 27.3 / 27C47`, `build_appstore.sh --enable-pcc --qwen4 PUH4GMFV56` + `ExportOptions-manual.plist`):**
  - `verify_appstore.py --app`, `verify_foundationmodels_symbols.sh` (`176` symbols, 0 missing/deprecated), and `verify_appstore.py --distribution` passed.
  - Signed entitlements verified identical to `164`: `declared-age-range = true`, `sensitivecontentanalysis.client = ['analysis']`, `private-cloud-compute = true`, `extended-virtual-addressing = true`, `increased-memory-limit = true`, `application-groups = ['group.com.token.TokenAI']`, `beta-reports-active = true`, `get-task-allow = false`.
- **App Store Connect (uploaded only — not submitted):**
  - Build ID: `5aa97b03-29e8-4043-8903-6c18a8148652` (`VALID`, `expired = false`, `usesNonExemptEncryption = false`).

## Artifact

- IPA: `build/appstore/2.6.5-165/export/TokenAI.ipa` (`101,874,008` bytes)
- SHA-256: `cd40f11e15e430033d62be642f1b7c2fac3b1cd9fb40d8b298ef7f894e38cabb`
- Upload receipt: `build/appstore/2.6.5-165/upload-receipt.json`
