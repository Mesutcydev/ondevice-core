# Token AI 2.6 (130) — TestFlight & App Store Prep

- **Version / Build**: `2.6` (`130`)
- **ASC App ID**: `6774354746` (`com.token.TokenAI`)
- **ASC Build ID**: `0275ba3a-8d52-4570-b291-34d5e89129f8` (`processingState: VALID`, `IN_BETA_TESTING`)
- **ASC Version ID**: `3f08e4cc-4f30-462f-bd03-59b1f8f0f043` (`PREPARE_FOR_SUBMISSION`, build `130` attached)
- **Xcode / SDK**: Xcode 27.2 (`27B52`), `iPhoneOS27.2.sdk`
- **Runtime**: `--enable-pcc --qwen4` (`build/Qwen4PrismNative/llama.xcframework`, `IOSLocalLLM-AppStore-PCC.entitlements`)
- **IPA SHA-256**: `cd9eeef157eb8d285091a58726b0a73ab376ae35e34a340b651944be81e0cf92`

## What changed

- **Cards in answers**: Native SwiftUI cards for tables, charts, diagrams, checklists, timelines, comparisons, facts, steps, stats, meters, notes, choices, options, and forms. Checklist ticks persist per message; choices/options/forms return directly as the next message; copy/share/speak/export produce lossless Markdown.
- **Slash command popup**: Typing `/` in the composer shows every command (`/diagram`, `/flowchart`, `/mindmap`, `/graph`, `/chart`, `/table`, `/timeline`, `/checklist`, `/compare`, `/steps`, `/mac`) with its purpose; tap to insert.
- **Small-model friendly grammar & sanitizer**: Adapted instructions and worked examples for 2–3B models, fence-aware bare JSON wrapping, mislabeled `json` fence handling outside JSON Mode, depth-aware repeated array key merging, phantom diagram endpoint materialization, single-point bar charts, and fence-aware bare role-line truncation.
- **Model-fit badge & warning colors**: Added Nanbeige, MiniCPM5/V, and Qwen-4 family recognition; separated `"tight fit"` vs. `"may not load"` on marginal pills; removed warning tint from GGUF tags and active download status; tuned light-mode warning orange (`#C2410C`, 5.18:1 on white) and dark-mode system orange (8.28:1 on `#1C1C1E`).

## Verified before upload

- UI/UX audit: 44pt minimum hit targets (`ODLayout.minimumHit`), `StudioPressStyle()`, concentric card radii (`StudioRadius.card` / `StudioRadius.small`), Dynamic Type accessibility layouts on Compare & Stats, VoiceOver summary on Canvas diagrams, `T.onAccentFill` dark-mode contrast.
- Entitlements diff vs. `2.5 (129)`: byte-for-byte identical across `TokenAI.app` (including PCC, increased-memory-limit, extended-virtual-addressing, app group), `TokenAIDownloads.appex`, and `TokenAIShare.appex`.
- Validators: `validate_open_source.sh`, `verify_appstore.py --source`, `verify_appstore.py --distribution`, `verify_foundationmodels_symbols.sh`, `scripts/tests` (39/39), `VoiceAgentOrb` (25/25), parser/sanitizer harness (29/29), compatibility verdict harness (5/5).
- Metadata attached: App Store `2.6` What's New + Promotional Text across all 11 App Store locales; TestFlight build `130` What to Test across all 15 TestFlight locales.
