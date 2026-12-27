# TokenAI 2.6.6 (170) — LFM3 on Liquid AI's engine

TestFlight build `170` for version `2.6.6` (`VALID`, `IN_BETA_TESTING` in the internal Test group, **not attached to a version or submitted**). Source commit: `9c7e57b` (engine `6b3c3fa`).

App Store version `2.6.5` (build `164`) was released on 2026-12-27 on the owner's request. Version `2.6.6` (`e62da09b-26de-47ae-9a84-9bb32ada79f1`) was then created as a draft with manual release; What's New and promotional text are set in 11 languages from `AppStoreMetadata/TokenAI-2.6.6`.

## What changed on top of 2.6.5 (168)

- **LFM3 1.7B + DFlash2 on `lfm3-metal`** (A19 or newer iPhones): see `Docs/LFM3_DFLASH2_AUDIT.md`. Every other model and device, and any failure of the engine, uses llama.cpp.
- **From 169, which was never uploaded:** Qwen4 DFlash2 limits and expert-cache routing (`0561c2c`), and models copied into the app's folders shown in the Models tab (`7a2822c`).

## Verification

- App and unit tests compile for iPhone. The unit tests were **not run**: they need a device.
- On an M4 with the real weights, decoding one token at a time: prefix reuse, stop, continue, top-p sampling and the llama.cpp fallback pass. The engine's fast path does not work on that GPU.
- **Not tested before upload:** the engine on an iPhone (correctness, speed, conversion, memory, heat) and the other models in this build.
- `scripts/build_appstore.sh --enable-pcc --qwen4` (Xcode 27.3, 27C47): source, bundle, symbol and distribution checks passed. Entitlements of the app and both extensions equal build 168's. New files in the app: `LFM3DraftVocab.bin` and the LFM Open License.

## Artifact

- IPA: `build/appstore/2.6.6-170/export/TokenAI.ipa` (102,936,232 bytes)
- SHA-256: `d49cb69010548e3090ee91f6393340b3fd566da1bd77ed33dc789bee8f00d2d9`
- App Store Connect build: `a71a2fe2-26a3-48d8-8de2-077e9198a727`
