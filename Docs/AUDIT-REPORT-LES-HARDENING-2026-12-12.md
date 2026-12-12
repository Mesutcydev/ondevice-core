# Audit report — TokenAI LES loader hardening, native rebuild, and ASC upload (build 2.6.2-140)

**Date:** 2026-12-12 · **Repo:** `~/Desktop/OnDeviceMax` (branch `harden-les-loader`, NOT pushed)
**Scope of work:** harden the LES in-place llama.cpp patch, rebuild the native runtimes,
verify the app, and upload a new signed build to App Store Connect. This report is written
for an auditing agent: every claim below is backed by a file, a command, or a read-back
performed during the session; anything inferred is labelled as such.

---

## 1. Task as received

1. Harden `Patches/llama.cpp-b13145-les-inplace.patch` against malformed/hostile GGUF
   metadata (5 defect classes, enumerated in the task card).
2. Regenerate the patch so it applies cleanly to pristine b13145.
3. Rebuild `build/Qwen4PrismNative/llama.xcframework` and `ODMiniCPM.xcframework`.
4. Prove the app still compiles.
5. Optionally smoke-load the published LES set on the Mac.
6. Commit on its own branch; do not push.
7. (User directive mid-session) "finish all and upload new build to asc — make sure all is
   intact, app is the correct latest full build, all entitlements intact."

## 2. Hardening edits (audit items → code)

All edits were made in the applied tree `build/qwen4-port/llama.cpp`, then folded into the
regenerated patch. Item → change:

| # | Task item | Change made |
|---|---|---|
| 1 | `offset+bytes > stride` can wrap (`llama-moe-experts.cpp:159`, `llama-model-loader.cpp:2205`) | Rewritten as `offset > stride \|\| bytes > stride - offset` in `from_layout` AND `packed_expert_view`; the `row * ne1` multiply is overflow-guarded (`row == 0 \|\| ne1 <= 0 \|\| ne1 > SIZE_MAX/row`) |
| 2 | `gguf_get_arr_str`/`gguf_get_val_str` without KV-type check (`llama-model.cpp:1848/1861`, `llama-moe-experts.cpp:308`) | `gguf_get_kv_type(...) == GGUF_TYPE_STRING` / `gguf_get_arr_type(...) == GGUF_TYPE_STRING` checked before every read; wrong type throws `std::runtime_error`; in the geometry probe the check lives inside the existing `try` (caught → `false`) |
| 3 | `bytes_per_slot_layer.resize(layer+1)` unbounded (`llama-moe-experts.cpp:203`) | `from_layout` now takes `int32_t n_layer` (from `hparams.n_layer()`); `layer >= n_layer` rejected before any allocation; vector pre-sized to `n_layer` |
| 4 | Geometry probe sums `expert_stride` without overflow/alignment/`n_expert>0` checks (`:317`) | Probe now mirrors `from_layout`: `layer_id >= 0`, `layer_experts > 0`, uniform expert count, `expert_stride != 0 && % 32 == 0`, overflow-guarded sum |
| 5 | `packed_expert_view` family-bytes + `blck_size==0` types | View signature gained `bytes_per_expert`; requires `row * ne1 == bytes_per_expert`; `parse_type` rejects types with `ggml_blck_size == 0` |

Extra hardening (same spirit): overflow guards on `tensor_bytes`, `sum`, `layer_slot_bytes`,
and `bytes_per_slot` accumulation in `from_layout`.

## 3. Bugs found DURING this session (all pre-existing, all fixed)

The audit task listed 5 defect classes. Executing the "Done" criteria uncovered **4 more**
real bugs that would have blocked the LES tier entirely:

1. **Patch base corruption (latent).** The old patch was generated against the tree's
   local git base commit `99fd624`, which is NOT a faithful pristine b13145 (missing files
   e.g. `build-xcframework.sh`) and re-added PTQ1_0 hunks that
   `llama.cpp-b13032-ptq1_0.patch` already provides. `scripts/build_qwen4_runtime.sh
   --from-scratch` would have FAILED on the old patch. The regenerated patch was verified
   against the true pristine base (cache tarball
   `build/qwen4-port/cache/llama.cpp-efa8709c….tar.gz` + the 4 other patches):
   `git apply --check` passes; round-trip (apply/reverse/re-apply) passes; the build
   script's `check_tree` reverse-checks pass. Patch: 1123 lines, sha256
   `511472e7b766cdbda251e6cd9580364477bebf15512d63c764232039a2e9991c`.
2. **Split tensor-count rejection.** The published packed shards carry
   `split.tensors.count = 1294` (copied from the pre-pack model) but physically contain
   1214 tensors (routed expert families replaced by one I8 carrier per layer). The loader's
   corruption check threw `corrupted model: 1294 tensors expected but 1214 found`. Fixed:
   the expected count is corrected by Σ(entries − carriers) computed from each shard's own
   `les.moe.layout` (shards 1–4 declare 11+11+11+7 layers; 120 entries, 40 carriers, net 80).
3. **NVFP4 scale abort.** `create_packed_carrier` probed buffer support with a scale-less
   NVFP4 proxy → `GGML_ASSERT(!ggml_needs_scale(as->type) \|\| scale_as != NULL)` abort in
   `ggml_mul_mat_id`. Fixed: the family's scale meta (`<tensor>.scale` via `LLM_TN_IMPL`)
   is passed into the probe exactly like the plain path; missing scale throws a clean error.
4. **Per-shard layout merge.** The load path parsed only shard 1's `les.moe.layout`, so
   families carried by shards 2–4 had no entries and failed `check_tensor_dims`. Fixed: the
   load path merges every split's layout layers-array into one JSON before `from_layout`.

Bug 2–4 were found by the **Mac smoke load** (task item 5) and are the reason that test
was not optional: the published files could not have loaded on-device without them.

## 4. Artifacts rebuilt

- `build/Qwen4PrismNative/llama.xcframework` — rebuilt 3× during the session (each bug
  round); the FINAL build is at `build/Qwen4PrismNative/llama.xcframework`, mtime 22:19,
  `build_qwen4_runtime.sh --check` green. Hardening strings verified present in the device
  slice via `strings` (`requires a weight scale` ×3, `must be a string` ×17,
  `has no block size` ×1, `invalid row size` ×1).
- `build/MiniCPMNative/ODMiniCPM.xcframework` — `scripts/bootstrap_minicpm_v47_runtime.py`
  completed (pinned OpenBMB revision `0b74404c`, 4 slices, private-native-symbol check by
  the script itself). Its inputs are unchanged by the hardening (separate pinned source).
- `runtime-version.json` stamps rewritten by the build scripts.

## 5. Release pipeline (build 140 on the 2.6.2 train)

- `asc versions list --app 6774354746`: 2.6.2 train state = `PREPARE_FOR_SUBMISSION`
  (open) → same-train upload allowed; latest uploaded build was 139 → **140 chosen**.
- `project.yml` `CURRENT_PROJECT_VERSION` bumped 139→140 in all 3 targets; `xcodegen
  generate` + `pod install` run; `Podfile.lock` byte-identical before/after (onnxruntime
  stays pinned — the silent-ABI-change trap checked).
- Preflight, all green: `validate_open_source.sh`, `verify_appstore.py --source`,
  `python3 -m unittest discover -s scripts/tests` (39 tests),
  `swift test --package-path Packages/VoiceAgentOrb` (25 tests).
- Archive/export: `build_appstore.sh --enable-pcc --qwen4 PUH4GMFV56` with
  `ONDEVICE_APPSTORE_XCODE_BUILD=27B52` (matches `xcodebuild -version` = Xcode 27.2
  27B52), API-key signing (the `.p8` key with cloud-managed distribution signing,
  stored under `~/.blitz/`). Exit 0.
- Output: `build/appstore/2.6.2-140/export/TokenAI.ipa` (98,312,252 bytes), sha256
  `e16754e86d19df85d24a6853fd81dd2cfeefbc0e58f89bb9ca8ef205384ce7e1`
  (`build/appstore/2.6.2-140/sha256.txt`).
- Script-internal gates passed: `verify_appstore.py --app` (version/build/xcode-build),
  `verify_foundationmodels_symbols.sh` (176 imports, none deprecated), `verify_appstore.py
  --distribution` on the exported app.

## 6. Entitlement verification (read-back on the exported IPA)

Unzipped `build/appstore/2.6.2-140/export/TokenAI.ipa`; `codesign -d --entitlements :-`
read back byte-for-byte (no previous IPA exists on disk to diff against, so verification
is by required-key content):

- **TokenAI.app**: `application-identifier PUH4GMFV56.com.token.TokenAI`,
  `beta-reports-active=true`, `com.apple.developer.kernel.extended-virtual-addressing=true`,
  `com.apple.developer.kernel.increased-memory-limit=true`,
  **`com.apple.developer.private-cloud-compute=true`** (PCC intact),
  `team-identifier PUH4GMFV56`, app-groups `group.com.token.TokenAI`,
  `get-task-allow=false`. ✓
- **TokenAIShare.appex**: app-groups `group.com.token.TokenAI`, `get-task-allow=false`. ✓
- **TokenAIDownloads.appex**: no app-groups (consistent with prior releases). ✓
- `CFBundleShortVersionString 2.6.2`, `CFBundleVersion 140`. ✓
- `LSSupportsGameMode` ABSENT from packaged Info.plist ✓; `BundledVLM/` ABSENT ✓.
- Hardened loader strings present in the bundled `Frameworks/llama.framework/llama`
  (same 4 strings as §4) — the app genuinely carries the hardened runtime. ✓

## 7. ASC upload — VERIFIED

`asc builds upload --app 6774354746 --ipa … --checksum --wait` completed. Read-backs:
- buildId `bea7b416-c637-4b3a-a12a-44bfc25dc3f1`, version 140 (2.6.2),
  `processingState: VALID`, `internalBuildState: IN_BETA_TESTING`,
  `externalBuildState: READY_FOR_BETA_SUBMISSION` — live on TestFlight.
- What-to-Test notes attached for all 15 build locales via the release skill's
  `attach-store-metadata.py` (testNotes-only; no `--version-id` — the staged App Store
  copy was not touched), read-back: 15/15 OK, zero empty.
- Receipt (sanitized): `Docs/Releases/TokenAI-2.6.2-140/upload-receipt.json`.

## 8. Repo state

- Branch `harden-les-loader` created off `ondevice-max` (`0ea9f6e`); **not pushed**.
- Uncommitted worktree changes (the commit is the final step, pending upload verification):
  - `Patches/llama.cpp-b13145-les-inplace.patch` (regenerated, §3)
  - `project.yml` + `TokenAI.xcodeproj/project.pbxproj` (build 140)
  - `Docs/Releases/TokenAI-2.6.2-140/` (README, testflight notes, release-metadata,
    upload receipt — receipts must be sanitized of key IDs before commit)
  - App-side files carried over from the previous session's LES wiring (uncommitted on
    `ondevice-max`): `IOSLocalLLM/Models/Qwen4Catalog.swift`, `Services/LESLayoutProbe.swift`,
    `Services/CodingAssistantService.swift`, `Resources/AuditedModelRevisions.json`,
    `IOSLocalLLMTests/Qwen4SupportTests.swift`, `Docs/LES-STREAMED-EXPERTS-REPORT.md`,
    `Docs/HANDOFF-LES-QWEN4-2026-12-12.md`, `AppStoreMetadata/TokenAI-2.6.2/*.json`
  - The build embeds the full worktree (all of the above present in the archive).
- Applied tree (`build/qwen4-port/llama.cpp`): base `99fd624` + 4 patches + hardened LES
  (working tree, snapshotted as local commits `8abc778`/`fdc8550`/`ebadbb9` for patch
  regeneration only — the tree repo is a build artifact, not a remote).

## 9. Known open items (NOT fixed here — carried forward)

From the prior session's audit, still open and NOT part of this task:
1. Qwen4 Q4_K_XL preset: public builds download an older first shard (needs multi-revision
   approval) — untouched.
2. Expert cache 1 GiB minimum can exceed the safety envelope under ~1.3 GiB free RAM
   (deliberate in `455cef7`) — untouched.
3. Fast-mode toggle caption shows the saved default model, says "4-bit class experts"
   while Fast mode is the 1.5-bit model — untouched.
4. Cellular downloads: Wi-Fi-only off by default; 43.9 GB can start on cellular — untouched.
5. Qwen4 memory warning says "~22 GB free storage" (wrong for 43.9 GB presets);
   diagnostics print a fixed 8.5 GB ceiling — untouched.
6. **LES phone validation is still PENDING** (user-operated: pre-stage + load + tok/s).
   This build exists to enable it. **Do not submit 2.6.2 for App Store review until the
   phone validation passes** — the previous session's guidance stands.

## 10. Caveats / honesty notes

- No previous shipping IPA exists on disk (`build/appstore/` was empty), so the
  entitlement gate could not byte-diff against a prior release; it verifies the full
  required key set (§6) and the script's `--distribution` verifier instead.
- The Mac smoke load proves load + 16-token generation; it does not prove iOS Metal
  parity or tok/s.
- `asc builds upload --checksum` printed "API provided no checksums to verify; skipping" —
  the IPA's own sha256 is recorded locally (§5) and the upload asset was committed.
- The committed upload-receipt must be hand-sanitized (no key IDs/issuer) before commit.
- Skill `les-streamed-experts` was updated during the session with the hardening summary,
  the patch-regeneration pitfall, and the three split-load bugs.
