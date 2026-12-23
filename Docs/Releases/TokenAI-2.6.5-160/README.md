# TokenAI 2.6.5 (160) — audit fixes and chat backup

TestFlight build `160` for version `2.6.5` (`VALID`), with `en-US` "What to Test" notes. `2.6.4` is live, so this build opens the `2.6.5` train. Source commit: `a576d6e5cc414737609811913b7791d47dbaa01e`.

TestFlight only: no App Store version was created and nothing was submitted for App Review.

## What changed on top of 2.6.4 (159)

See `CHANGELOG.md` `[2.6.5]` (code in `d933f80`).

## Verification

- HostContracts, `OnDeviceUI`, local API, download cleanup, MiniCPM and quantization checks, Python script tests, `validate_open_source.sh`, `validate_localizations.py` (1,733 keys, 14 languages) — passed.
- `QA/NativeUI` suite: 134 tests, 115 passed, 1 skipped, 18 failed; the same 18 fail on `972e2cc`, before these changes.
- Signed export: `ONDEVICE_APPSTORE_XCODE_BUILD=27C47 ./scripts/build_appstore.sh --enable-pcc --qwen4 PUH4GMFV56` — bundle, distribution and FoundationModels symbol checks (176 symbols, 0 missing/deprecated) passed.
- IPA compared with `2.6.4 (159)`: all 3 targets are `2.6.5 (160)`, `MinimumOSVersion=27.0`; only expected content changed.
- Not run on a physical iPhone before the upload.

## Artifact

- IPA: `build/appstore/2.6.5-160/export/TokenAI.ipa` (`101,554,823` bytes)
- SHA-256: `5d793156a745aeb7d3b47d365e646e4d8a96557f3ff42f8970a33104b5709278`
- Upload receipt: `upload-receipt.json`
- TestFlight notes: `testflight-notes-en-US.txt`
