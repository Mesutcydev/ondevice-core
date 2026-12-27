# Audit: `Liquid4All/lfm3-metal` & LFM3 DFlash2 Drafter Integration

Date: 2026-12-21 · Audited upstream commit: `Liquid4All/lfm3-metal@18ba8fc8ee` · Collection: `https://huggingface.co/collections/LiquidAI/lfm3-drafters`

> **Update, 2026-12-27: the engine is now vendored** in `IOSLocalLLM/Services/LiquidMetal`, from
> `Liquid4All/lfm3-metal@2ac2333bb1`, for LFM3 1.7B text chat with its DFlash2 drafter only. What resolved each
> blocker of section 2:
>
> 1. **License:** upstream added the LFM Open License v1.0; the project owner confirmed being under its revenue threshold.
> 2. **Private API:** it is only in Liquid's demo app, none of which is vendored.
> 3. **Hardware:** used only where the GPU is `MTLGPUFamilyApple10` (A19 and newer), not on Mac. Others keep llama.cpp.
> 4. **Python pipeline:** `lfm_convert.mm` makes the same files on the device from the published GGUFs.
>    `scripts/tests/lfm3_metal_convert_check.py` compares it with `lfm.py` byte for byte.
> 5. **Product invariants:** cancel, prefix reuse, prefill-only runs and top-p were added. The normal admission,
>    residency and thermal checks still run first, and any problem (memory, storage, conversion, a wrong self-check
>    answer, two unfinished attempts in one build) falls back to llama.cpp.
>
> Behaviour differences from llama.cpp: top-k is at most 64 ("off" means 64), and the repetition penalty's 64-token
> window includes the end of the prompt. The converted files take about 1.8 GB in the model's `LiquidMetal` folder.
> The rest of this document describes the state on 2026-12-21.

## 1. Summary

We audited `Liquid4All/lfm3-metal` to determine what Token AI can safely adopt and how to support Liquid AI's new DFlash2 speculative drafters (`LFM3-1.7B-DFlash2-GGUF` and `LFM3-VL-2B-DFlash2-GGUF`).

- **`lfm3-metal` source code is NOT vendored or copied.** The repository ships with no license (`license: null`, no `LICENSE` file, no copyright/SPDX headers), uses private thermal APIs unsuitable for App Store / TestFlight distribution, targets Apple10-only GPUs (`A19`/`A20`/`M5`/`M6`), requires offline Python repacking, and bypasses Token AI's runtime coordination invariants.
- **The DFlash2 GGUF drafters ARE cleanly usable today.** Both published GGUF repositories carry **LFM Open License v1.0** (`LICENSE` SHA-256 `4d28ca14dedc0b3d0fcc2b3339f0e79931faa33874f3d24f522183a8fc70068c`, byte-for-byte identical to `LICENSES/Models/LiquidAI--LFM3-1.7B-GGUF/LICENSE`), and Token AI's existing `llama.cpp` `b13145` runtime (`build/Qwen4PrismNative`) already contains native `LLM_ARCH_LFM3`, `LLM_ARCH_DFLASH` (`VARIANT_DFLASH2`), recurrent-state rollback (`llm_arch_supports_rs_rollback`), `common_speculative_impl_draft_dflash2`, and lossless rejection sampling (`common_sampler_sample_and_accept_n_rejection`).

## 2. Technical Audit of `Liquid4All/lfm3-metal`

| Technique in `lfm3-metal` | What it does | Benefit / Applicability |
| --- | --- | --- |
| Metal 4 Neural Accelerators (`MTLGPUFamilyApple10`) | Per-core matrix/tensor units introduced in A19 / M5 (`lfm.metal`, `vision.metal`, `MetalPerformancePrimitives`). | High throughput on A19/A20/M5/M6, but excludes M1–M4 Macs and iPhone 15/16 Pro. |
| DFlash2 tree verification (`df2_select` / `df2_tree`) | Verifies a best-first tree of up to 15 candidates (greedy) from the selector's top-16 lattice in a single forward pass with parent-indexed shortconv states. | Highest acceptance (~5.0–5.88 tokens/verify on SpecForge/MMSpec). Currently absent in `llama.cpp` `b13145`, which verifies a single chain through the selector lattice. |
| Screened int4 `lm_head` with error bounds | Quantizes the tied FP16 `lm_head` to symmetric int4 with per-row error bounds (`head.err`), rescoring only exact FP16 rows that can exceed the bound. | Significant bandwidth savings on decode/verify when memory-bound. Future candidate optimization for `llama.cpp`/Metal. |
| Frequency-pruned draft vocabulary (`token_freq_mix.npy`) | Limits the drafter's head to the top 48k (text) or 96k (vision) of 128k tokens while verifying against the full vocabulary. | Cuts draft head cost without altering the target distribution. Future candidate if added cleanly with licensed corpus metadata. |
| 2-deep GPU-queued speculative cycles | Keeps cycle positions inside a GPU state buffer (`st`) so CPU streams accepted tokens without round-trip stalls. | Reduces host-GPU synchronization overhead; incompatible as-is with `llama_decode` / cancellation boundaries without larger runtime changes. |
| Q4_0 drafter with Q8_0 selector tables | Keeps `selector_predecessor.weight` and `selector_successor.weight` in Q8_0 while quantizing remaining matrices to Q4_0 (~232 MB vs 686 MB BF16). | **Adopted directly** via Liquid's published GGUFs (`LFM3-1.7B-DFlash2-Q4_0.gguf`, `LFM3-VL-2B-DFlash2-Q4_0.gguf`). |

### Hard Blockers Against Vendoring `lfm3-metal`

1. **No license:** `Liquid4All/lfm3-metal` has no `LICENSE` file or SPDX headers at `18ba8fc8ee`. Per `AGENTS.md`, unclear-license material cannot be added to this repository.
2. **Private iOS API:** `ios/App/Thermal.m` dynamically resolves private `IOHIDEventSystemClient*` APIs via `dlsym` and explicitly warns never to submit to App Store or TestFlight.
3. **Hardware floor:** Fails hard unless `[dev supportsFamily:MTLGPUFamilyApple10]` (excludes M1–M4 Macs and iPhone 15/16 Pro).
4. **Offline Python asset pipeline:** Requires `lfm.py` and `token_freq_mix.npy` to repack GGUF weights into a custom `.bin` layout before running.
5. **Missing product invariants:** No cancellation hooks, no multi-turn KV prefix reuse, no tool calling, no `ModelResidency` / `MemoryAdvisor` / `DeviceSafetyMonitor` coordination, and no vision-in-chat integration.

## 3. What Token AI Adopts Now

Both drafters are added as optional, user-downloaded `.utility` companion packs pinned to audited Hugging Face commits:

| Drafter repo | Pinned revision | Artifact | Size | Target model |
| --- | --- | --- | ---: | --- |
| `LiquidAI/LFM3-1.7B-DFlash2-GGUF` | `d061c25fbbc1c516a1e0ff077e0195bf860d2277` | `LFM3-1.7B-DFlash2-Q4_0.gguf` | `231_948_000` B | `LiquidAI/LFM3-1.7B-GGUF` |
| `LiquidAI/LFM3-VL-2B-DFlash2-GGUF` | `029d22bdaef815fd6ec44e9a6b01521b947a1729` | `LFM3-VL-2B-DFlash2-Q4_0.gguf` | `231_948_064` B | `LiquidAI/LFM3-VL-2B-GGUF` |

### Runtime Design (`tokai-spec-shim` + `LlamaCppBridge`)

- Uses existing `llama.cpp` `b13145` (`libllama-common.a` already linked into `llama.xcframework`):
  - `LLM_ARCH_LFM3` exports layer inputs (`res->t_layer_inp[il] = cur`) and supports direct recurrent-state snapshot rollback (`rs_replay = false`; `draft_n_max = 7` / `n_rs_seq = 8` on iOS to fit a single 8-row Metal MMA tile, `15` / `16` on Mac Catalyst).
  - `VARIANT_DFLASH2` matches all 81 tensors and GGUF metadata keys (`block_size = 16`, `conv_kernel_size = 2`, `conv_group_size = 16`, `selector_rank = 256`, `selector_top_k = 16`, `target_layers = [3, 7, 11, 19, 23]`, `mask_token_id = 124893`).
  - **Zero-anchor-replay verify-before-inject loop:** holds the previous sampled token, drafts up to `draft_n_max` tokens (7 on iOS, 15 on Mac Catalyst) starting at `nPast`, immediately evicts the draft noise block at `nPast`, verifies `[sampled, draft...]` at `[nPast .. nPast + nDraft]`, runs `common_sampler_sample_and_accept_n` (greedy) or `common_sampler_sample_and_accept_n_rejection` (`temp > 0`) first, injects only the `acceptedCount` target layer-input rows via `tokai_spec_process` (avoiding wasted inject and per-step draft KV rollback), and rolls back target KV/shortconv state at `nPast + acceptedCount` on partial acceptance. Per-step `draft` / `verify` / `sample` / `inject` timings are emitted in `GGUF DFlash2 stats`.
  - **Multimodal alignment:** `generateMultimodal` and `describe` forward encoded image chunks into the DFlash2 draft KV cache through `mtmd_helper_decode_image_chunk`'s post-decode callback (`tokai_spec_process_embd`).
  - **Safety & fallback:** `TOKAI_SPEC_KIND_MTP` stays dormant (`k_tokai_mtp_enabled = false`, `LlamaCppVLM.speculativeVerifyLoopReady = false`). DFlash2 activates only for LFM3 1.7B / LFM3 VL 2B on Metal with sufficient headroom, nominal/fair thermal state, and Low Power Mode off; any init, allocation, rollback, or alignment error degrades cleanly to plain decoding.
  - **End of reply:** `common_sampler_sample_and_accept_n_rejection` accepts past end-of-reply (the greedy variant stops). The app cuts the verified tokens there before inject and rollback; recurrent memory allows one rollback per decode, so a leftover tail would force a full prefill on the next turn.
  - **State checkpoints:** LFM3 refuses partial rollback beyond the last verify batch, so chats with thinking (stripped from history) restore a saved state like Qwen4 does. A checkpoint is used only when the drafter's own KV can be trimmed to the same point; otherwise both are prefilled again.
  - Runs on all Apple Silicon hardware (not restricted to Apple10).
  - **Tool calls:** stopping at a call keeps the target and drafter state, so the follow-up reads only the call's tail and the result. A native tool result must not change the system prompt: anything ahead of the tool list forces a full prefill. iPhone 18 Pro Max, 1.7B, first token after a calculator call: 574 ms before, 54 ms after.

## 4. Future Roadmap

- **Shared draft/target compute buffers:** Track upstream `llama.cpp` PR #34202 (`d316259b11`) to reduce peak compute-buffer footprint when a DFlash2 draft context is active alongside its target.
- **Draft tree verification:** Revisit multi-path tree verification once upstream `llama.cpp` supports parent-indexed recurrent/shortconv rollback (or if Liquid publishes a permissively licensed Metal 4 backend).
- **Screened int4 `lm_head` & draft vocab pruning:** Evaluate clean-room Metal kernel / `llama.cpp` implementations once hardware profiling shows `lm_head` bandwidth dominating decode on LFM3.
- **Upstream `dflash` post-b13145 fixes:** Monitor `c67eecf646` (erf GELU, non-LFM3) and `ffed92e852` (optional attention biases, not present in LFM3 DFlash2) for future runtime bumps.
