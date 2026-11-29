# Token AI 2.3.1 (120) — adaptive GGUF windows and Continue

Build **2.3.1 (120)** was uploaded to App Store Connect on 2026-11-29 and
reported **VALID** (build `578321ce-f5bd-4ccd-aa18-ae9cad774e88`), in the
internal Test group. It is not attached to an App Store version and nothing was
submitted for review.

## Why 2.3.1

App Store version 2.3 (build 119) is READY_FOR_SALE, so the 2.3 train is
closed; a 2.3 (120) upload would be rejected with 90062/90186.

## What changed (source `fef87e6`, bump `e3e485c`)

- Standard GGUF models size their context at load from the model's KV cost
  (read from the GGUF header) and the free memory: up to 16,384 tokens on
  12 GB iPhones, 8,192 on others. LFM3 costs about 22 KB per token and gets
  the full window. Compact Gemma and Bonsai 2.5 keep their windows.
- "Full" response length asks for half the active window (8,192 tokens on a
  16K window); the cool-device cap is 8,192 on 12 GB and 6,144 on 8 GB.
- A Continue button under a reply that stopped at its token limit.
- The GGUF repetition penalty works (window 64 instead of the disabled -1).
- Settings shows the real response length; the composer's length choice is
  kept across launches.

## Checked before upload

- Host tests: `scripts/test_minicpm_v47.sh --lfm3-omni`, 90 tests, 0 failures.
- `scripts/validate_open_source.sh`.
- UI test `testCutOffReplyOffersContinue` on an iPhone 18 Pro Max simulator
  (QA/NativeUI host), light and dark screenshots.
- `scripts/verify_appstore.py` on the archive and on the exported IPA
  (signed distribution, version, build, Xcode 27B52).

## Not checked

- Nothing ran on an iPhone before upload. The 16K window on Metal, heat over
  an 8,192-token reply and Continue after a real cut-off need a 12 GB device.
- Mac replay (LFM3-Omni 2B Q4_0, "Create a pagoda garden in a single HTML
  file", b11960): the model either returns a small page in 450-600 tokens
  (thinking on, or some seeds at temperature 0.7) or repeats CSS rules until
  the budget ends, at 3,072 and at 8,192 tokens, with or without the
  repetition penalty. The larger budget does not change that. LFM3 1.7B text
  was not replayed.

## Build configuration

- `ONDEVICE_APPSTORE_XCODE_BUILD=27B52 ./scripts/build_appstore.sh --bonsai25 PUH4GMFV56`
  (runtime `build/LFM3OmniPrismNative`; conditions `LFM3_EXPERIMENTAL`,
  `LFM3_OMNI`, `BONSAI25_PTQ1`). The script's automatic export fails with the
  cloud signing permission error, as for 118 and 119; the IPA was exported
  with `ExportOptions-manual.plist` (same three App Store profiles, valid to
  2027-10-01, and the local Apple Distribution certificate).
- The version bump also needs CITATION.cff, SBOM.spdx.json and a CHANGELOG
  section, or `validate_open_source.sh` stops the build.
- IPA SHA-256: `b0e56152724ce42f3b0038e82cdf4a66d64ee92b90f88054b0e613f16544ce8c`.
