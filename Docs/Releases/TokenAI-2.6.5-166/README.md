# TokenAI 2.6.5 (166) — Prefill Sync for Decode Rate Timing & Sampler Telemetry

TestFlight/validation build `166` for version `2.6.5` (`VALID`, `exempt`, **uploaded only — not attached or submitted**). App Store version `2.6.5` (`ded0bc91-57b5-438d-b0f5-147d3e279cf3`) remains `WAITING_FOR_REVIEW` with build `164` (`6585608d-0a99-402b-bb11-73d86d8c64a9`, submission ID `2b4a9a08-a7bd-4aa8-a7a9-6f6d546b5266`). Source commit: `ee1abe0`.

## What changed on top of 2.6.5 (165)

- **Prefill GPU sync before decode timing (`LlamaCppBridge.swift`):**
  - Added `if deferredDFlash2Slice != nil { llama_synchronize(c) }` right before `GGUF prefill complete` and `let startTime = Date()` so async GPU prefill wait (~`32–33 ms`) is no longer charged into decode `rate=` (fixing `120.14` vs true `~160 tok/s` on Turn 2 and `95.00` vs true `~137 tok/s` on Turn 1).
- **Sampler telemetry (`LlamaCppBridge.swift`):**
  - Logged `temp=`, `topP=`, and `rep=` in `GGUF DFlash2 stats`.
- **Sweep harness (`Qwen4SupportTests.swift`):**
  - Added `TOKAI_LFM3_SWEEP=1` 5-config sampler comparison inside `test_lfm3RealAppMultiTurnSpeed`.

## Verification

- **Physical `xoxo7` (`iPhone19,3`, 12.15 GB RAM) — 5-config sweep on 288-token Turn 2 prose (`ctx=16384`, tool system prompt):**
  - `t0.10_k50_p0.95_r1.10`: `100.84 tok/s`, `avg=2.25`, `forkSteps=3/128`, `draft=6.3`, `verify=15.7`, `sample=0.3`, `inject=0.1`, `alive=true`
  - `t0.10_k50_p0.95_r1.05`: `91.73 tok/s`, `avg=2.05`, `forkSteps=1/140`, `draft=6.3`, `verify=15.7`, `sample=0.3`, `inject=0.1`, `alive=true`
  - `t0.10_k50_p0.95_r1.00`: `95.12 tok/s`, `avg=2.13`, `forkSteps=2/135`, `draft=6.4`, `verify=15.7`, `sample=0.2`, `inject=0.1`, `alive=true`
  - `t0.20_k50_p0.95_r1.05`: `98.93 tok/s`, `avg=2.26`, `forkSteps=1/127`, `draft=6.4`, `verify=16.0`, `sample=0.3`, `inject=0.1`, `alive=true`
  - `t0.00_k00_p1.00_r1.00`: `106.35 tok/s`, `avg=2.52`, `forkSteps=69/114`, `draft=6.5`, `verify=16.7`, `sample=0.2`, `inject=0.1`, `alive=true`
  - `t1` (`40` tok): `106.65 tok/s` (up from `99.45 tok/s` with prefill-sync fix alone).
- **Source & Hygiene:** `verify_appstore.py --source` and `validate_open_source.sh` (`1,733` keys, `14` languages, `29` icons) passed.
- **Archive & Export (`Xcode 27.3 / 27C47`, `build_appstore.sh --enable-pcc --qwen4 PUH4GMFV56` + `ExportOptions-manual.plist`):**
  - `verify_appstore.py --app`, `verify_foundationmodels_symbols.sh` (`176` symbols, 0 missing/deprecated), and `verify_appstore.py --distribution` passed.
  - Signed entitlements verified identical to `164` and `165`: `declared-age-range = true`, `sensitivecontentanalysis.client = ['analysis']`, `private-cloud-compute = true`, `extended-virtual-addressing = true`, `increased-memory-limit = true`, `application-groups = ['group.com.token.TokenAI']`, `beta-reports-active = true`, `get-task-allow = false`.
- **App Store Connect (uploaded only — not submitted):**
  - Build ID: `c58874d7-5873-4e21-bd73-c798b5403fd7` (`VALID`, `expired = false`, `usesNonExemptEncryption = false`).

## Artifact

- IPA: `build/appstore/2.6.5-166/export/TokenAI.ipa` (`101,875,934` bytes)
- SHA-256: `fe035f69b42eb62a026cedbe5a5472459cf4f0f13260f7fdaa96b8f97a8e1328`
- Upload receipt: `build/appstore/2.6.5-166/upload-receipt.json`
