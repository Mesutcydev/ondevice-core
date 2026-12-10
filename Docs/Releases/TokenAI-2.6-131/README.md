# Token AI 2.6 (131) — TestFlight

- **Version / Build**: `2.6` (`131`)
- **ASC App ID**: `6774354746` (`com.token.TokenAI`)
- **ASC Build ID**: `71e8cf8b-60ce-4c4a-adc5-4dc53d285662` (`processingState: VALID`, `IN_BETA_TESTING`)
- **Xcode / SDK**: Xcode 27.2 (`27B52`), `iPhoneOS27.2.sdk`
- **Runtime**: `--enable-pcc --qwen4` (`build/Qwen4PrismNative/llama.xcframework`, `llama.cpp b13145` + `Patches/llama.cpp-b13032-ptq1_0.patch` + `Patches/llama.cpp-b13145-apple-moe-prefill.patch`, `IOSLocalLLM-AppStore-PCC.entitlements`)
- **IPA SHA-256**: `377c7a296ec4325026a20658e2ea013d53386d21023342f88ee64218b4a0f450`

## What changed

- **Phase 1 — Swift prefill & hybrid cache tuning**:
  - Raised hybrid MoE prefill micro-batch from `128` to `512` on 12 GB iPhones (`1024` on 16 GB, `2048` on 24 GB+ Macs) while keeping compact Gemma pinned at `64`.
  - Scaled `n_threads_batch` independently from decode threads (`6` on 6-core iPhones, up to `12` on Macs), enabled conservative Metal MoE LRU expert caching (`moe_cache_size`, capped at 1 GiB on iPhones / 4 GiB on Macs), and switched Qwen4 Metal KV cache to `Q8_0` with explicit Flash Attention (`LLAMA_FLASH_ATTN_TYPE_ENABLED`), all with graceful load-time fallback.
  - Added idle background system-prompt prewarm after Qwen4/MiniCPM5 load plus bounded sequence-state checkpoints (`llama_state_seq_*_ext`) so Turn 1 and multi-turn chats reuse prefilled DeltaNet/QSA prefixes instead of re-prefilling from token 0.
- **Phase 2 — `llama.cpp` runtime upgrade (`b13032` → `b13145`)**:
  - Includes upstream PR `#34038` (iOS MoE cache `F_NOCACHE` direct I/O) and `llama_prefetch_rows` lazy PLE prefetching.
  - Added tracked `Patches/llama.cpp-b13145-apple-moe-prefill.patch` cherry-picking upstream PRs `#34226` (Apple-wide macOS/Catalyst `F_NOCACHE` direct I/O), `#34165` (zero-blit idle shared-memory Metal transfers), and `#34015` (deferred PLE gather overlapping with Layer 0).

## Verified before upload

- Entitlements diff vs. `2.6 (130)`: byte-for-byte identical across `TokenAI.app` (PCC, increased-memory-limit, extended-virtual-addressing, app group, `beta-reports-active: true`, `get-task-allow: false`), `TokenAIDownloads.appex`, and `TokenAIShare.appex`.
- Binary probes confirmed Phase 1 Swift symbols (`GGUF system prefix prewarmed`, `GGUF checkpoint restored`) and Phase 2 `llama.framework` direct I/O MoE cache strings in the signed IPA.
- Validators: `validate_open_source.sh`, `verify_appstore.py --source`, `verify_appstore.py --distribution`, `verify_foundationmodels_symbols.sh`, `scripts/tests` (39/39), `Packages/VoiceAgentOrb` (25/25), `scripts/build_qwen4_runtime.sh --check`, `xcodebuild build-for-testing` (generic/platform=iOS).
- TestFlight build `131` What to Test updated across all 15 TestFlight locales (`empty=[]`).
