# Handoff — Qwen4 UD-Q4_K_XL preset + sandbox-containment fixes + tokai-spec-shim reconstruction

Date: 2026-12-11 · Branch: `ondevice-max` (worktree `~/Desktop/OnDeviceMax`) · All work verified on-device (iPhone 18 Pro Max "xoxo7", UDID `00008160-000614E01EE8000A`)

## 1. What this session set out to do

User request: "Keep the current version at the download library and add the new ones" — i.e. add a higher-quality Qwen4-35B-A3B quantization alongside the existing one, without breaking anything. Context: competitor apps ("TensorFold") run the 48 GB RadixArk **NVFP4** checkpoint of Qwen4-35B-A3B; our app runs the **unsloth UD-IQ1_S** GGUF (1.5-bit, 21.3 GB) on 12 GB iPhones.

## 2. Decision taken (from the earlier audit)

- The RadixArk NVFP4 checkpoint is SGLang/Blackwell-targeted compressed safetensors; Metal in our pinned llama.cpp **rejects NVFP4** for MUL_MAT/MUL_MAT_ID (`ggml-metal-device.m:1279,1341`), so a native NVFP4 path is not feasible without upstream kernel work.
- Best available option: **unsloth UD-Q4_K_XL** (4-bit experts, 36.24 GB, 2 shards, MTP head embedded) — same quality tier as the NVFP4 recipe, Metal-native, zero runtime changes.
- UD-IQ1_S stays untouched (iPhone tier). UD-Q4_K_XL is **Mac-only** (`.macOnly`), mirroring the Bonsai-27B-ternary precedent.

## 3. Code changes (app, uncommitted in this worktree)

| File | Change |
|---|---|
| `IOSLocalLLM/Models/Qwen4Catalog.swift` | Added the UD-Q4_K_XL block: revision pin `3260a77d6f04ad2a5b227b1915b6a1d148140fad` (the "official Qwen4 MTP update" commit — the original IQ1_S pin `85a51187…` predates the 4-bit shards), shard filenames + exact byte sizes (24_719_106_144 + 11_520_258_240), file allowlist (+ LICENSE/README, engram/ excluded), `udQ4KXLStorageDirectoryName = "Qwen4-35B-A3B-GGUF-UD-Q4_K_XL"`, helpers `isUDQ4KXL(_:)` and `isIQ1SPresetDownload(id:repoID:)`, and the new preset entry (`id: qwen4-35b-a3b-ud-q4-k-xl`, `approxRAMBytes: 10_500_000_000`, `.macOnly`, llamaCpp runtime). 2026-12-12 ~00:55: also added the NVFP4 Q8-trunk iPhone & Mac tier (`qwen4-35b-a3b-nvfp4-q8t`, see §9). |
| `IOSLocalLLM/Models/AssistantModelCatalog.swift` | New optional field `var storageDirectoryName: String? = nil` on `AssistantModel`. Nil for every existing preset → zero behavior change. Codable-safe (optionals decode via decodeIfPresent). |
| `IOSLocalLLM/Services/ModelDownloadCenter.swift` | `buildCatalog`: per-preset destination via `preset.storageDirectoryName ?? repoID-tail`; branch ternary now keys the Qwen4 entries on **preset id** (both quants share repoID `unsloth/Qwen4-35B-A3B-GGUF`); allowlist assignment id-scoped; longDescription for the Q4 row. `DownloadableModel.start()`: the 12 GB RAM gate now goes through `Qwen4Catalog.isIQ1SPresetDownload(id:repoID:)` so the Q4 sibling is never caught by it (its refusal path is `.macOnly`). |
| `IOSLocalLLM/Services/CodingAssistantService.swift` | `preStagedDirectory(for:)`: when `storageDirectoryName` is set, resolves **only** `LLMModels/<storageDirectoryName>` (early return) — otherwise the generic repo-tail/hub-cache candidates could accept the sibling quantization as "staged". |
| `IOSLocalLLM/Services/ODBridge.swift` | Preset lookup for the "open model" route is id-first, repoID fallback. |
| `IOSLocalLLMTests/Qwen4SupportTests.swift` | `presets.count` 1→2; new tests: Q4 catalog metadata (sizes/allowlist/`macOnly`/storage dir/revision distinct from IQ1_S pin), gate exclusion test, `AssistantModel` Codable round-trip for the new field. |
| `IOSLocalLLM/Services/HFDownloadScope.swift` | **Bug fix** (see §4): `contains(path:)` now compares both sides through the canonical form. |
| `IOSLocalLLM/Models/ModelStoragePaths.swift` | **Bug fix** (see §4): new `normalizedComparisonPath(_:)` + `isInside(root:_:)` uses it. |
| `IOSLocalLLM/Services/BackgroundDownloadJournal.swift` | **Bug fix** (see §4): symlink-walk loop + resolved-prefix guards in `validate` use the canonical form. Net diff vs HEAD: only these guards; the temporary debug instrumentation was fully removed (file is otherwise identical to HEAD). |
| `scripts/bootstrap_minicpm_v47_runtime.py` | NOT ours — pre-existing uncommitted change (simulator slice). Left as-is. |

## 4. Bugs found and fixed (all pre-existing, exposed by the new preset)

**iOS 27 Foundation path-form divergence.** `URL.appendingPathComponent` returns URLs whose `.path` is the symlink-resolved `/private/var/...` form, while `.standardizedFileURL.path` keeps the sandbox's `/var/...` form — and `resolvingSymlinksInPath()` never re-expands `/var`. Any containment check comparing one raw form against the other rejects paths that point at the same location.

1. **`HFDownloadScope.contains`** — compared candidate (resolved) against root (unresolved) → *every allowlisted download with subdirectory file paths* (UD-IQ1_S included!) failed `BackgroundDownloadJob.validate` with CocoaError 259 "incorrect format" at job start. Fixed by canonicalizing both sides (dot-segment removal + `/private/var` → `/var` alias collapse) via `ModelStoragePaths.normalizedComparisonPath`.
2. **`ModelStoragePaths.isInside`** — same mixed-form issue → `createDirectory(at:root:)` threw `outsideSandbox` for legal targets. Fixed with the same helper.
3. **`BackgroundDownloadJournal.validate` symlink-escape walk** — the `while cursor.path.hasPrefix(home.standardizedFileURL.path + "/")` loop never matched (cursor resolved, home unresolved) → **symlink escapes were never actually rejected**; the existing `symlinkEscapeIsRejected` test only passed because bug #1 threw first. After fixing #1 the latent bug surfaced; the walk + resolved-prefix guards now use the canonical form and the test passes for the right reason.

Note: `standardizedFileURL` also strips `..`, so traversal protection is preserved (covered by `HFDownloadScopeTests.cancellationDoesNotMatchSiblingDirectoryPrefixes`).

## 5. The lost `tokai-spec-shim` — reconstruction (major incident inside the session)

During the session, the repo's `build/` tree was wiped by something outside this agent (repeatedly; never by this agent — only `build/test-dd` was ever removed here). Casualties included the entire `build/qwen4-port/llama.cpp` patched tree, whose **app-local, never-committed files** were:

- `tools/mtmd/tokai-spec-shim.mm` + `.h` (the MTP speculative-decoding C shim, 9 `tokai_spec_*` exports consumed by Swift via the llama.framework umbrella header)
- tree-local edits to `build-xcframework.sh` (`LLAMA_BUILD_COMMON=ON`, shim compile/link/header-copy)

Recovery attempted and exhausted: Trash, APFS local snapshots (none), Time Machine (disk unmountable), every other clone on the machine (TokenAI, OnDeviceLAS, CodeLens, "Ondevice Mac studio", "TokenAI 2"), compiled .o files, mdfind. **Gone.**

Reconstruction (user-approved path "reconstruct from contract"):

- **Contract source of truth:** `LlamaCppBridge.swift` call sites (init params struct fields, process/begin/draft/accept/seq_rm semantics) + `Docs/Releases/TokenAI-2.6-133/README.md` (depth-1, p_min 0.75, verify-loop semantics "mirror common/speculative.cpp").
- **Implementation basis:** the tree's own `common/speculative.{h,cpp}` (DRAFT_MTP driver) — the shim is a thin C wrapper over `common_speculative_init_from_params` / `_init` / `_begin` / `_process` / `_draft` / `_accept`; `tokai_spec_seq_rm` is a direct `llama_memory_seq_rm` on the drafter's memory.
- **Files recreated:** `tools/mtmd/tokai-spec-shim.h` (public contract, shipped via the framework Headers umbrella), `tools/mtmd/tokai-spec-shim.mm` (implementation), and `build-xcframework.sh` re-patched: `LLAMA_BUILD_COMMON=ON`, shim header copied to Headers, shim compiled per-slice with the same SDK/arch flags (inside `combine_static_libraries`, after sdk/arch resolution — watch ordering), shim.o force-loaded into the dylib, `libllama-common{,-base}.a` and `vendor/cpp-httplib` linked.
- **Verified:** `build_qwen4_runtime.sh --check` passes (the check itself requires `_tokai_spec_init` in the device slice); 8 tokai symbols exported; MiniCPM runtime (`build/MiniCPMNative/ODMiniCPM.xcframework`) rebuilt too (needs `python3.13` — the script uses `hashlib.file_digest`).

## 6. MTP status — important architectural finding

Live verification harness (`~/Desktop/mtp-verify/`: `mtp-verify.mm` + downloaded UD-IQ1_S shards, links the macOS slice) proved:

1. The reconstructed shim's full lifecycle works: init (n_max=1), begin, process (drafter catch-up decode with h_nextn state pairing), graceful failure paths.
2. **b13145 enforces strict KV position continuity (`Y = X + 1`) on every `llama_decode`** (normal-text path in `llama-batch.cpp`, the M-RoPE guard only relaxes it for n_pos_per_embd > 1). The app's shipped verify batch **replays the anchor position** (already in the target KV from the previous decode) → `llama_decode` rejects it outright.
3. Consequently **MTP was effectively dormant in production**: the app's own `try?` init + `n_max <= 0` checks disabled spec at the first failed batch and every generation ran plain (that is also why the loop's verify-decode failure was never user-visible).
4. The depth-1 fallback (decode the draft alone, no anchor) needs a **one-position recurrent-state rollback** on mismatch, and Qwen4's hybrid DeltaNet memory refuses partial `seq_rm` even with `n_rs_seq` = 1 or 2 on the target context — the missing piece is the recurrent-snapshot semantics (target `n_rs_seq` wiring + the drafter's `n_rs_seq` is hard-zeroed in `common/speculative.cpp`'s `init_result::impl`).
5. A legal redesigned verify loop exists (hold the previous decode's sampled prediction, decode only the drafted token, compare, on mismatch `seq_rm` + re-decode the target's own token) — validated up to the rollback step in the harness; blocked only by item 4.

**Shipped state: off at init (audit follow-up).** `tokai_spec_init` returns NULL while `k_tokai_spec_enabled = false`, so the app decodes plainly with zero drafter cost. The first reconstruction instead returned 0 from `draft()` but still built the MTP context per generation, ran a drafter decode on every token via `process()`, and switched the target context to per-token h_nextn extraction (`llama_set_embeddings_nextn(ctx_tgt, true)` in the driver constructor, never reset): pure overhead plus GGML_ASSERT exposure for no benefit. The draft body is live code again (compiled and type-checked) behind the init gate. App side, `LlamaCppVLM.speculativeVerifyLoopReady = false` forces the MTP policy off (breadcrumb `mtp=off`), so loads also skip the NextN head (`load_mtp`) and never map its weights.

**Enablement path for a future session:** (a) thread `n_rs_seq` into the drafter context (patch `common/speculative.cpp`'s hard-coded `cparams.n_rs_seq = 0` → `params.speculative.draft.n_max`) and wire target-context `n_rs_seq` in `LlamaCppBridge.loadModelAndContext`; (b) flip `k_tokai_spec_enabled` in the shim and `LlamaCppVLM.speculativeVerifyLoopReady` in the app (edit it via `Patches/llama.cpp-b13145-tokai-spec-shim.patch`); (c) port the harness's held-prediction verify loop to `LlamaCppBridge.generateText`'s spec section; (d) re-run `~/Desktop/mtp-verify` (plain vs spec streams must be identical) and confirm acceptance stats in the app breadcrumbs ("GGUF MTP spec stats · accepted > 0").

## 7. Test evidence (device: xoxo7)

| Run | Scope | Result |
|---|---|---|
| Qwen4SupportTests (multiple) | 18 cases incl. new Q4 tests | **18/18 pass** |
| Focused five suites (final, shipped runtime) | Qwen4 + HFDownloadScope + BackgroundDownloadJournal + ModelStoragePaths + HFDownloadCancellation | **30/30 pass, TEST SUCCEEDED** |
| Focused three suites after the NVFP4 preset (2026-12-12) | Qwen4SupportTests (21, incl. `test_qwen4NVFP4Q8TCatalogMetadata` + `test_qwen4NVFP4Q8TDownloadWiring`) + HFDownloadScope + ModelStoragePaths | **34/34 pass, TEST SUCCEEDED** |
| Full bundle minus ModelLoadCoordinatorTests | 1036 cases | **1032 pass / 4 fail — all 4 pre-existing** (same signatures before and after): `CoreAIZooCatalogTests.testJuliaRemainsMacOnly…` (catalog has `zoo-julia-1-512` the test doesn't know), `Edge0ModelArtifactsTests.testWrong{Architecture,ExpertGeometry}…` (validator reports `missingFile(lora_edge0_8b.safetensors)` before the arch check), `LocalAPIServerTests.testHTTPRequestIdentifiesUnsupportedChunkedBody`. |
| ModelLoadCoordinatorTests | excluded | Flaky on device: each full-bundle run hung at a *different* case with "SWIFT TASK CONTINUATION MISUSE: wait() leaked its continuation" — pre-existing test-infra issue, unrelated to this diff. **Fixed 2026-12-12:** the nested `Latch` did not inherit `@MainActor`, so its async `wait()` ran on the global executor and raced `open()`; pinned to `@MainActor`. |
| 2026-12-12 fixes, 30 iterations | 3301 cases | ModelLoadCoordinator + the 4 formerly failing suites + Qwen4Support, `-test-iterations 30 -run-tests-until-failure`: **0 failures**. The 4 failures were stale tests (Julia-1 512 pack, Edge0 fixtures missing the now-required LoRA file, a multi-line literal dropping the final `\n` of `\r\n\r\n`). |
| `scripts/validate_open_source.sh` | repo hygiene + localization | pass |
| `build_qwen4_runtime.sh --check` | runtime artifact | pass (8 tokai symbols) |

## 8. Environment facts the next agent must know

- **`build/` gets wiped by something outside this agent** (happened ≥2×, destroyed the qwen4-port tree mid-session). Regeneration: `./scripts/build_qwen4_runtime.sh --from-scratch`. The shim `.h/.mm` and the `build-xcframework.sh` wiring now live in `Patches/llama.cpp-b13145-tokai-spec-shim.patch`, which `--from-scratch` applies and `check_tree` verifies (verified: fresh extract + the four patches reproduces the live tree byte-for-byte). Edit the shim in the tree, then regenerate the patch against pristine upstream; `check_tree` fails if the two drift.
- `scripts/bootstrap_minicpm_v47_runtime.py` needs **`/opt/homebrew/bin/python3.13`** (system 3.9 lacks `hashlib.file_digest`).
- Disk pressure is real (hit 1.3 GiB once). `build/test-dd` (DerivedData) is regenerable; never delete Codex data / Cursor chats / BeetCode models.
- Device tests require the phone **unlocked** (auto-lock paused runs; a paused XCTest run hangs and must be killed + rerun) — and xcodebuild `test` installs the host app, so argent UI automation cannot run concurrently.
- Time Machine destination "Mcy" exists but fails to mount.

## 9. Deliberately NOT done (open items)

- Public (App Store/TestFlight) builds: both Qwen4 repos are now in `AuditedModelRevisions.json` (`unsloth/...` @ `85a51187`, `Hugme06/...NVFP4-GGUF` @ `5199bf8c`, the user's own repo). Public builds force the audited revision, so the Mac-only UD-Q4_K_XL preset downloads `85a51187`'s shard 1 (same size, older file than the `3260a77d` pin research builds use); harmless with MTP off.
- NVFP4 (CORRECTED 2026-12-12 ~00:55): the original "Metal cannot execute NVFP4 matmuls in this runtime" claim was WRONG — a re-check of the tree found `mul_mm_tensor_nvfp4` / `mul_mm_id_tensor_nvfp4` Metal templates, CPU `quants.c` support, and the W4A4 `scale`/`input_scale` loader wiring all present in this b13145 tree. Engine proof (`build/nvfp4-engine-proof.mm`, links a /tmp/om-macos build): `ggml_mul_mat_ext(NVFP4 weights, F32 activations, scalar input_scale)` reproduces the F32 reference at rel-RMS ≈ 1.01 on both CPU and Metal (M4). The iPhone & Mac NVFP4 tier is now shipped in this catalog as `qwen4-35b-a3b-nvfp4-q8t` (repo `Hugme06/Qwen4-35B-A3B-NVFP4-GGUF` @ `5199bf8c4228cda730d5dc10a5708c53498ecb23`, six `Q8T-*-of-00006` shards, 43.87 GB, Q8_0 trunk so the hybrid residency ~4.6 GB fits 12 GB iPhones; the BF16-trunk export would not). The repo + CodeLens pin are managed by the parallel session — see `~/Desktop/nvfp4-gguf/AGENT-COORDINATION.md`; never re-upload to that repo without coordination.
- MTP enablement (§6).

## 10. Quick verification recipe

```bash
cd ~/Desktop/OnDeviceMax
./scripts/build_qwen4_runtime.sh --check                     # runtime + shim symbols
xcodebuild test -workspace TokenAI.xcworkspace -scheme TokenAI \
  -destination 'platform=iOS,id=00008160-000614E01EE8000A' \
  -derivedDataPath build/test-dd \
  -only-testing:IOSLocalLLMTests/Qwen4SupportTests \
  -only-testing:IOSLocalLLMTests/HFDownloadScopeTests \
  -only-testing:IOSLocalLLMTests/BackgroundDownloadJournalTests \
  -only-testing:IOSLocalLLMTests/ModelStoragePathsTests \
  -allowProvisioningUpdates
```
Expect: **TEST SUCCEEDED, 30 cases passed.**
