# TokenAI 2.6.2 (140) — LES loader hardening + split-load fixes

Build 140 of the 2.6.2 train. Release-type: TestFlight (internal validation).
Do NOT submit the 2.6.2 App Store version with this build until LES phone validation passes.

## What changed

Native runtime (`llama.xcframework`, `build/Qwen4PrismNative`) rebuilt from the
qwen4-port tree with a hardened + corrected LES in-place loader
(`Patches/llama.cpp-b13145-les-inplace.patch`, regenerated — 1123 lines):

1. **Hardening (audit items)** — malformed/hostile GGUFs now fail with thrown
   errors instead of aborting the app:
   - wrap-safe bounds checks: `offset > stride || bytes > stride - offset`
     (from_layout + packed_expert_view); overflow-guarded sums everywhere.
   - KV type checks before `gguf_get_val_str` / `gguf_get_arr_str` for
     `les.moe.layout` / `les.moe.requires` (wrong type previously hit
     GGML_ASSERT).
   - `from_layout` takes `n_layer` and rejects `layer >= n_layer` (previously
     unbounded `resize(layer + 1)`).
   - geometry probe mirrors from_layout checks (alignment, `n_expert > 0`,
     overflow-guarded stride sums).
   - `packed_expert_view` requires `row * ne1 == bytes_per_expert` (overflow-
     guarded); `parse_type` rejects quant types with `blck_size == 0`.
2. **Split-load fixes found by the Mac smoke load of the published LES set**
   (pre-existing graft bugs that blocked the load entirely):
   - `split.tensors.count` (1294, copied from the pre-pack model) is corrected
     by Σ(entries − carriers) over every shard's own `les.moe.layout`
     (packed shards 1–4 declare 11+11+11+7 layers; the packed files physically
     carry 1214 tensors).
   - `create_packed_carrier` passes the family's scale meta into the
     MUL_MAT_ID buffer-support probe — a scale-less NVFP4 proxy aborted in
     `ggml_mul_mat_id`.
   - the load path merges every split's `les.moe.layout` into one layout
     before `from_layout` (previously only shard 1's layers had entries).
3. **Patch base fix**: the old patch never applied cleanly to the true
   pristine base (`--from-scratch` was silently broken); regenerated against
   the cache tarball and verified with `git apply --check` on a fresh
   extraction + 4 patches.

`ODMiniCPM.xcframework` re-verified via `scripts/bootstrap_minicpm_v47_runtime.py`
(pinned source unchanged; rebuilt clean, private native symbols confirmed).

## Verification

- Patch: pristine `git apply --check` + `build_qwen4_runtime.sh --check` (reverse).
- Mac smoke load: llama-server with `-m shard1 --shard 2..6` over the published
  `build/les-pack/les-hf/` set — loads and generates (16 tokens) with the
  hardened loader. (llama-cli only forwards the last `-m`; use llama-server
  directly for split sets.)
- Preflight: validate_open_source.sh, verify_appstore.py --source,
  scripts/tests (39), VoiceAgentOrb swift test (25) — all green.
- App Store export: build_appstore.sh --enable-pcc --qwen4 (Xcode 27B52);
  verify_appstore.py --distribution passed.
- Entitlements (codesign read-back on the exported IPA):
  - TokenAI.app: application-identifier, beta-reports-active, extended-virtual-
    addressing, increased-memory-limit, **private-cloud-compute**, team-identifier,
    app-groups `group.com.token.TokenAI`, get-task-allow=false.
  - TokenAIShare.appex: app-groups `group.com.token.TokenAI`.
  - TokenAIDownloads.appex: no app-groups (unchanged from previous releases).
  - LSSupportsGameMode absent; BundledVLM/ absent.
  - CFBundleShortVersionString 2.6.2, CFBundleVersion 140.
  - Hardened loader strings present in the bundled
    `Frameworks/llama.framework/llama`.

## Remaining (NOT done here)

- **Phone validation of the LES tier** (user-operated): pre-stage the set into
  `Documents/LLMModels/Qwen4-35B-A3B-NVFP4-Q8T-LES-GGUF/`, load
  `qwen4-35b-a3b-nvfp4-q8t-les`, compare tok/s vs the 139 baseline. See
  `Docs/HANDOFF-LES-QWEN4-2026-12-12.md`.
- Full device regression suite before any TestFlight promotion to App Store.

## Artifact

- IPA: `build/appstore/2.6.2-140/export/TokenAI.ipa`
- SHA-256: `build/appstore/2.6.2-140/sha256.txt`
- Upload: see `upload-receipt.json`.
