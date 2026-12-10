# Token AI 2.6 (132) — TestFlight

- **Version / Build**: `2.6` (`132`)
- **ASC App ID**: `6774354746` (`com.token.TokenAI`)
- **ASC Build ID**: `a46f5adf-003d-4ae9-8297-6b1ebaa21fab` (`processingState: VALID`)
- **Xcode / SDK**: Xcode 27.2 (`27B52`), `iPhoneOS27.2.sdk`
- **Runtime**: `--enable-pcc --qwen4` (`build/Qwen4PrismNative/llama.xcframework`, `llama.cpp b13145` + `Patches/llama.cpp-b13032-ptq1_0.patch` + `Patches/llama.cpp-b13145-apple-moe-prefill.patch`, `IOSLocalLLM-AppStore-PCC.entitlements`)
- **IPA SHA-256**: `d11c8a12e59cb83cb90524c69622667cc2a00958f54a38247c983f2d539b839c`

## What changed (from real iPhone 19,3 2.6-131 diagnostics)

- **Turn-1 system-prompt prewarm hit**:
  - Wired `CodingAssistantView`'s active GitHub repository tool addendum (`ggufSystemPromptAddendumProvider`) into `scheduleGGUFSystemPrewarm` and refreshed prewarm on workspace changes so idle prewarm matches Turn 1 verbatim.
  - Added a BPE-safe `.baseSystem` checkpoint right before `template.systemSuffix` inside `LlamaCppVLM.prewarmPrefix(systemBody:systemSuffix:)` so even turns that inject per-turn system addenda (Answer Cards, JSON Mode, attached files, web context) restore the base system prompt instead of falling back to offset `0` on hybrid DeltaNet models.
  - Avoided splitting single-batch incremental prefills into two flash MoE sweeps (`decodeFrom == 0 || remainingTokens > physicalBatchSize`).
- **2 GiB Metal MoE LRU expert cache on 12 GB+ iPhones**:
  - Raised `GGUFPerformanceTuning.moeCacheBytes` on 11 GB+ devices from `spare/3` (cap `1 GiB`) to `spare/2` (cap `2 GiB`), using observed 4.49 GB spare headroom while still leaving >3 GB free and preserving automatic load-time fallback to `0`.
- **1024 prefill micro-batch on 12 GB+ iPhones**:
  - Raised `.qwen4`/`.minicpm5` `prefillBatchSize` on 11 GB+ devices from `512` to `1024` (with existing automatic fallback to `512`), collapsing 513–1024 token prompts into one flash MoE sweep.

## Verified before upload

- Entitlements diff vs. `2.6 (131)`: byte-for-byte identical across `TokenAI.app`, `TokenAIDownloads.appex`, and `TokenAIShare.appex`.
- Validators: `validate_open_source.sh`, `verify_appstore.py --source`, `verify_appstore.py --distribution`, `verify_foundationmodels_symbols.sh`, `scripts/tests` (39/39), `xcodebuild build-for-testing` (`generic/platform=iOS`).
- TestFlight build `132` What to Test updated across all 15 TestFlight locales (`empty=[]`).
