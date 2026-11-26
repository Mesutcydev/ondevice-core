# Token AI 2.3 (119) — complete rebuild with the LFM3-Omni features restored

Build **2.3 (119)** was uploaded to App Store Connect on 2026-11-26 and reported
**VALID** (build `e28ce802-155c-4d85-8174-db302eb7ef3e`), attached to App Store
version 2.3 (`4c4c5fb6-af7c-46ab-8bae-31c574e62380`, PREPARE_FOR_SUBMISSION).

## Why it exists

Build 2.3 (118) was compiled from the `ondevice-max` branch, which never
received the merge of the `lfm3-omni`/`ui-audit-fixes` work: it shipped the
Bonsai 2.5 model but none of the LFM3-Omni features that builds 89-116 carry.
(119) merges `ui-audit-fixes` into `ondevice-max` and rebuilds with **both**
feature sets:

- LFM3-Omni 2B (photos, video with sound, Lens Clip, Lens Live, Omni
  dictation and the Omni voice) on the llama.cpp b11960 runtime.
- Ternary Bonsai 2.5 27B PTQ1_0 on the b11960 + PTQ1_0 port
  (`build/LFM3OmniPrismNative`, `scripts/build_bonsai25_runtime.sh`).
- Everything else from 2.1.4-2.2: voice recovery, translations, the design
  pass, and the audit fixes.

## Build configuration

- Runtime: `build/LFM3OmniPrismNative` (b11960 + `Patches/llama.cpp-b11960-ptq1_0.patch`).
- Compilation conditions: `LFM3_EXPERIMENTAL`, `LFM3_OMNI`, `BONSAI25_PTQ1`.
- Xcode 27.2 (27B52); archive verified by `scripts/verify_appstore.py`.
- Export used manual signing with the downloaded App Store profiles and the
  local `Apple Distribution: MESUT CAN YAGCI (PUH4GMFV56)` certificate — the
  ASC API key lacks cloud-managed distribution access, so automatic signing
  fails with `Cloud signing permission error` (same as the 118 flow, see
  `manual_export.py` in the 118 folder).
- IPA SHA-256: `76c5970b04d07b82b772acf781fd7123ae61f1e1e1f474ca2b96bd71bbf8baf5`.

## Notes

- The What's New texts (11 locales) describe the Bonsai 2.5 addition relative
  to the live 2.2 release and were already set for (118); they carry over.
- `pod install` needs the ONNX Runtime 1.30.0 pods copied from a sandbox that
  still has them: `download.onnxruntime.ai` currently serves a broken TLS
  certificate and 404 for its pod archives (Microsoft CDN-side issue).
