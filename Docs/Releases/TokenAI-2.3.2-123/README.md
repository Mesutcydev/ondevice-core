# Token AI 2.3.2 (123) — Companion GGUF filtering & hybrid repo selection

Build **2.3.2 (123)** was uploaded to App Store Connect on 2026-12-02 for
TestFlight distribution, with `en-US` "What to Test" notes attached. Nothing
was submitted for App Store review. The 2.3.2 train was still open, so the
same marketing version carried the next build number (122 → 123).

## What changed

- **Layer A — On-disk classifier & GGUF header reader (`LocalModelFileValidator.swift`):**
  added pure-Foundation `GGUFFileClassifier` covering filename tokenization
  (`mmproj`, `imatrix.gguf`, `dspark`, `dflash`, `dflash2`, `eagle3`,
  `eagle 3`, `lilicorr`, `gemma4 assistant`, `gemma 4 assistant`), soft
  deprioritization (`draft`, `drafter`, `lora`, `adapter`), false-positive
  guards (`RWKV-5-Eagle-7B`, `Model-imatrix-Q4_K_M`, `DraftWriter-7B`, stub
  magic fixtures), and a 64 KB GGUF v2/v3 header parser rejecting
  `general.architecture` in `dflash`/`eagle3`/`gemma4-assistant`/`clip` and
  `general.type` in `adapter`/`imatrix`. Unified `ggufLLM`, `ggufProjector`,
  `hasValidGGUFTextModel`, and generic weight validation, and aligned
  `LocalModelImportService` and `ModelCatalogTypes`.
- **Layer B — Remote Hugging Face variant selection (`HFModelDownloadManager.swift`, `HFSearchService.swift`):**
  added `selectingOneGGUFVariant(from:)` and `containsOnlyCompanionGGUFs(...)`
  so hybrid and multi-file repos (e.g. `vaultpls/LFM3-1.7B-Looped`) download
  only the standalone LLM GGUF (and matching projector when present) while
  dropping speculative drafters and redundant `model.safetensors`, failing fast
  on drafter-only repos, and displaying accurate estimated sizes in HF Search.
- **Layer C — `llama.cpp` load-time guard (`LlamaCppBridge.swift`):**
  checks `general.architecture` and `general.type` right after
  `llama_model_load_from_file` so manually imported or renamed companion files
  fail with a clear error naming the file and architecture instead of
  `Failed to create llama context`.
- **Release bookkeeping:** bumped `CURRENT_PROJECT_VERSION` from `122` to `123`
  across all three targets in `project.yml` and added the 2.3.2 changelog entry.

## Checked before upload

- `xcodebuild build-for-testing -workspace TokenAI.xcworkspace -scheme TokenAI -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO` (including new unit tests in `LocalAIFoundationTests.swift`)
- `scripts/validate_open_source.sh`
- `python3 scripts/verify_appstore.py --source`, `--app` (archive), and `--distribution` (signed IPA)
- `./scripts/build_bonsai25_runtime.sh --check`
- `./scripts/verify_zoo_catalog.sh --appstore` and `python3 scripts/verify_zoo_downloads.py`
- `./scripts/verify_foundationmodels_symbols.sh` (176 symbols checked, 0 deprecated/missing)
- Signed distribution IPA (`de6dd498bd139a25b92b775df5a2b821b15d35604a9825293316e1b4f4d03e91`, 87,670,029 bytes): `unzip -tq` clean, uploaded via `asc builds upload` and verified `processingState = VALID` with `en-US` What to Test notes attached.
