# TokenAI 2.6.2 (141) — audit follow-ups on top of 140

Build 141 of the 2.6.2 train. Release type: TestFlight (internal validation).
Do NOT attach this build to the 2.6.2 App Store version or submit it until the
LES phone validation and the on-device unit suite pass. The App Store version
still has build 137 attached.

## What changed (commit 4c0f7e8)

App:
- Expert cache: removed the 1 GiB auto floor that could exceed 3/4 of spare
  memory; the per-device cap now also applies to manual picks.
- Fast mode: turning it off returns to the tier it came from (plain or LES);
  the toggle reads the active model; caption says "1.5-bit experts".
- Runtime sheet: cache picker hidden for LES (always runs with the cache off);
  Auto/Manual reflects the loaded model; readouts update only for the load
  that won.
- MoE log capture cleared at each load; diagnostics report the memory
  ceiling that actually applies; storage text says 22–44 GB.
- Download rows match by folder name before the first-same-repo fallback.
- Audited pins: one repo may list several space-separated revisions. The
  unsloth Qwen4 repo lists UD-IQ1_S (85a51187) and the Mac-only UD-Q4_K_XL
  (3260a77d), so public builds fetch Q4_K_XL at its own pin again.
  `verify_appstore.py --source` checks every catalog pin is listed.

Native runtime (`llama.xcframework`, rebuilt with `scripts/build_qwen4_runtime.sh`):
- `les.moe.requires` must be an array before its element type is read
  (a scalar KV previously hit GGML_ASSERT and aborted the app).
- The LES layout rejects per-layer `n_expert_used` mismatches (the graph uses
  one value). All published LES shards use 8 on every layer.
- Patch regenerated; fresh tarball + all 5 patches equals the build tree.

`ODMiniCPM.xcframework` is unchanged (it does not use the qwen4-port tree).

## Verification

- Compile gate (`build-for-testing`, generic iOS): TEST BUILD SUCCEEDED.
- `verify_appstore.py --source`, `validate_open_source.sh` (1596 keys,
  14 languages), scripts/tests (39), VoiceAgentOrb (25): all green.
- Mac smoke with the rebuilt llama.cpp: SmolVLM2 single file and a 3-way
  split answer "Paris"; the published 6-shard LES set loads and generates
  (83 s, 0.3 t/s on a 16 GB Mac — not representative of the phone).
- Export: `build_appstore.sh --enable-pcc --qwen4 PUH4GMFV56` (Xcode 27.2
  27B52, API-key signing); its internal gates passed.
- `verify_appstore.py --app <extracted app> --distribution --expected-build 141`
  passed. Info.plist 2.6.2 / 141, no GameMode key, no BundledVLM, both new
  loader strings in `Frameworks/llama.framework/llama`, multi-pin JSON bundled,
  entitlements: increased-memory-limit, private-cloud-compute, app group,
  get-task-allow=false.

## Not done (needs the phone)

- On-device unit suite (`xcodebuild test` on xoxo7), including the two new
  expert-cache cases in `Qwen4SupportTests`.
- LES tier validation: free ~44 GB (keep the plain Qwen4 set), pre-stage, load,
  compare tok/s. See `Docs/HANDOFF-LES-QWEN4-2026-12-12.md`.

## Artifact

- IPA: `build/appstore/2.6.2-141/export/TokenAI.ipa` (98,315,656 bytes)
- SHA-256: `533085c739430318dea513c1e4033852f92db44437ad1d02c00fa8dbe3a2e805`
- Upload: see `upload-receipt.json`.
