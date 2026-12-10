# Token AI 2.6 (133) — Qwen4 MTP speculative decoding

## Changes
- **Qwen4 speculative decoding (MTP)**: the model's built-in NextN head drafts
  tokens that the target verifies in a single pass. Depth-1 drafting + a
  `p_min 0.75` confidence gate, tuned from on-device Metal measurements
  (llama.cpp #33832: depth 2/3 slower for MoE models). Engages only on
  full-Metal loads (or with a sidecar `mtp-*.gguf` on hybrid loads) and
  auto-off under thermal/low-power pressure; every failure path degrades to
  plain decoding. Verify-loop semantics mirror llama.cpp
  `common/speculative.cpp` (logits-index pairing, mismatch rollback of the
  rejected position only, drafter KV rollback via `tokai_spec_seq_rm`).
- **MoE expert cache**: 12 GB iPhone cap 2 GiB → 3.25 GiB (measured 2.9 GB
  peak footprint at 2 GiB on build 132, so ~2.2 GB jetsam headroom remains);
  24 GB+ tier at 8 GiB.
- Runtime: `tokai-spec-shim` + `llama-common` packed into all three
  `llama.xcframework` slices (device / simulator / Catalyst);
  `build_qwen4_runtime.sh --check` now hard-fails if the shim is missing.
- Policy and cache tests updated in `Qwen4SupportTests.swift`.

## Build
- Xcode 27.2 (27B52), SDK iPhoneOS27.2, flags `--enable-pcc --qwen4` (identical to 2.6-132).
- IPA: `export/TokenAI.ipa`, 83,833,843 bytes,
  SHA-256 `affa61862b7145a2c94b0183c4986f53208f496e29bf7f438ceaabd4032b1403`.
- Entitlements byte-identical to 2.6-132 for `TokenAI.app`,
  `TokenAIDownloads.appex`, `TokenAIShare.appex` (PCC, increased-memory-limit,
  extended-virtual-addressing, app group, beta-reports-active).
- `tokai_spec_init` symbols verified in the bundled `llama.framework` (9 exports).

## TestFlight
- Build ID `7602597b-ac45-4c8b-b7ee-86fda01d6ed4`, `processingState: VALID`,
  `internalBuildState: IN_BETA_TESTING`.
- What-to-Test set for all 15 locales, zero empty entries verified.
- App Store train 2.6 remains `WAITING_FOR_REVIEW` (build 132); TestFlight
  upload did not disturb the review.
