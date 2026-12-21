# TokenAI 2.6.4 (155) — LFM3 DFlash2 mobile Metal tuning & phase timings

TestFlight build `155` for version `2.6.4` (`VALID`), with `en-US` TestFlight "What to Test" notes updated. Source commit: `d3e11261c702b87f3ca9469539eac3a6981ef3bb`.

Not attached to App Store version `2.6.4` or submitted for App Review.

## What changed on top of 154

- **Single-tile Metal MMA draft depth on iOS:** Added `LlamaCppVLM.defaultDFlash2DraftMax` (`7` on iOS with `n_rs_seq = 8`, `15` on Mac Catalyst with `n_rs_seq = 16`). Because `ggml-metal-common.cpp` splits few-row MMA kernels at `GGML_METAL_MMA_TILE_ROWS = 8` (`rt = ne11 > 8 ? 2 : 1`), `draft_n_max = 7` keeps both the 8-token verify batch and 8-token draft block on one `rt = 1` MMA tile (`GGML_METAL_MMA_KIND_BLK` for Q4_0 and Q8_0), halving 128K `lm_head` and radix `top_k` work.
- **Verify-before-inject loop:** Removed the pre-verify `tokai_spec_process(..., verifyCount)` call and per-step `tokai_spec_seq_rm` rollback. `decodeWithDFlash2` now verifies first via `tokai_spec_verify`, injects only the `acceptedCount` rows from `ctx_tgt`'s `layer_inp_dev` buffer before rolling back target memory, and never injects rejected tokens.
- **Per-phase timing telemetry:** Added `nMax` and `ms/step draft=... verify=... sample=... inject=...` to the `GGUF DFlash2 stats` Diagnostics breadcrumb.
- **Docs:** Updated `Docs/LFM3_SUPPORT.md` and `Docs/LFM3_DFLASH2_AUDIT.md`.

## Verification

- `xcodebuild -workspace TokenAI.xcworkspace -scheme TokenAI -destination 'generic/platform=iOS' CODE_SIGN_ALLOWED=NO build-for-testing` — `** TEST BUILD SUCCEEDED **`.
- `python3 scripts/verify_appstore.py --source` — passed.
- `./scripts/validate_open_source.sh` — passed (1,596 keys, 14 languages; 29 brand icons; repo hygiene).
- `swift test --package-path Packages/VoiceAgentOrb` — 25/25 passed.
- `./scripts/test_minicpm_v47.sh`, `--lfm3-experimental`, `--lfm3-omni` — 91/91 passed in each mode.
- Signed export: `ONDEVICE_APPSTORE_XCODE_BUILD=27C47 ./scripts/build_appstore.sh --enable-pcc --qwen4 PUH4GMFV56` — `verify_appstore.py --app`, `verify_foundationmodels_symbols.sh` (176 symbols, 0 missing/deprecated), and `verify_appstore.py --distribution` passed.
- App Store Connect:
  - Build ID `ebdc3125-9dbc-4b0f-9a46-c1370205560e`, `processingState=VALID`, `expired=false`, `usesNonExemptEncryption=false`.
  - `en-US` TestFlight "What to Test" notes updated (`betaBuildLocalizations` ID `40817b82-1ce5-4aa9-b342-a07a9702d51d`).
  - Note: `asc builds upload --wait` stalled during discovery polling after commit; the build was verified `VALID` directly via `asc builds list` / `asc builds info`, and `en-US` notes were attached via `asc builds test-notes update`.

## Artifact

- IPA: `build/appstore/2.6.4-155/export/TokenAI.ipa` (`101,117,369` bytes)
- SHA-256: `5da1a885a76314d153c887482da10362bc5330d6eb42c71fa1a23a8ae2250121`
- Source commit: `d3e11261c702b87f3ca9469539eac3a6981ef3bb`
- Upload receipt: `upload-receipt.json`
- TestFlight notes: `testflight-notes-en-US.txt`
