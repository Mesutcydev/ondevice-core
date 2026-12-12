# LES Streamed Experts — Implementation Report

**Date:** 2026-12-12
**Author:** TokenAI agent (Hermes), for cross-agent audit
**Status:** Runtime graft + GGUF export + app wiring shipped; device tok/s validation pending phone download

---

## 0. One-paragraph summary

We adopted the **LES (lookahead expert scheduling)** streamed-expert runtime from
`tc-mb/llama.cpp-omni` into the TokenAI llama.cpp runtime (`build/qwen4-port/llama.cpp`),
published an LES-layout repack of the Qwen4-35B-A3B NVFP4 Q8-trunk GGUF, wired a new
catalog preset + download path + expert-cache suppression in the app, and validated the
whole chain on macOS. The decisive on-device measurement (MiniCPM5 15B, same engine,
same phone): the plain layout **cannot load at all** on a 12 GB iPhone while the LES
layout **runs at 8.7–10.3 tok/s**.

## 1. What LES is and why it matters here

LES keeps routed experts inside the model file, repacked **expert-major**: for each
layer one I8 "carrier" tensor holds `gate|up|down` for every expert contiguously, so
the runtime reads exactly one expert per `pread` and the OS pages bytes in on demand.
Upstream baseline numbers (their MiniCPM-V 4.7 35B ablation on iPhone 18 Pro Max 12 GB):
3.38 → 20.51 tok/s across scheduling + layout + mixed precision + speculative stages.

## 2. On-device measurement that justified the port (GO/NO-GO)

Vehicle: their fork's LComni debug app, re-signed under `com.token.LESMeasure`
(profile minted via ASC API for our team), launched with `xcrun devicectl … -- -engine-selftest`.

| MiniCPM5 15B-A2.5B Q4_K_M (identical bytes) | iPhone 18 Pro Max 12 GB |
|---|---|
| Plain GGUF | mmap refused (`Cannot allocate memory`); plain-read fallback dies allocating a 2530 MB expert buffer — **cannot load** |
| LES-packed (byte-move verified identical) | **loads and generates 8.7–10.3 tok/s** (decode pread ≈ 21.7 GB / 12 s) |

Mac (M4) numbers are NOT decisive for this decision — RAM + page cache absorb streaming
(M4: plain 49.6 vs LES 50.4 tok/s, noise). Only the phone regime shows the difference.

## 3. Runtime graft (our tree)

Base: `build/qwen4-port/llama.cpp` @ commit `99fd624` ("b13145 base", the 4 existing
patches baked in). Source of the ported code: `tc-mb/llama.cpp-omni` @ `76819dd`.

**Baked patch:** `Patches/llama.cpp-b13145-les-inplace.patch` (8 files, applies cleanly
to `99fd624`, verified; wired into `scripts/build_qwen4_runtime.sh` — apply order after
the shim patch, `check_tree` reverse-checks it).

### 3.1 New files
- `src/llama-moe-experts.{h,cpp}` — layout parser (`from_layout`, per-layer carrier +
  per-family `expert_stride`/`offset_in_expert` entries), region binding. In-place mode
  only; no slot-bank dependency.
- App side: `IOSLocalLLM/Services/LESLayoutProbe.swift` — Swift GGUF KV scanner that
  detects `les.moe.layout` (32 MiB window, never touches tensor data). Bug found in
  bring-up: the KV walk must start at **buffer offset 0** (the read begins at file
  offset 24).

### 3.2 Modified
- `include/llama.h` — `llama_moe_experts_geometry` + `llama_moe_experts_geometry_from_file`.
- `src/llama-model-loader.{h,cpp}` — `llama_moe_region` bookkeeping, `packed_carrier_ctx`,
  `create_packed_carrier` (proxy MUL_MAT_ID buffer selection, rejects REPACK bufts,
  mmap host-buffer rule kept), `packed_expert_view` (strided views, **idempotent**,
  does **not** advance `n_created`), `init_mappings(…, prefetch_limit)` — load-time
  prefetch bounded at the first carrier offset.
- `src/llama-model.{h,cpp}` — after `load_arch_hparams`: LES gate (arch must be
  `minicpm5_moe`/`qwen4exp`), `les.moe.requires` capability check
  (`moe.expert_major_packed_v1`), `moe_packed` + `moe_packed_begin`; the centralized
  hook in `llama_model_base::create_tensor` (better than per-arch edits — one
  interception, plain files pass through untouched). **Scale attachment intentionally
  still runs for views** (NVFP4 `.scale`/`.input_scale` are ordinary resident file
  tensors; the graph needs them attached to the view exactly like a plain tensor).
- `src/CMakeLists.txt` — add `llama-moe-experts.cpp`, link `vendor::nlohmann`.
- Context pool headroom: `create_tensor`'s `ctx_for_buft` adds `n_layer*10` metadata
  slots (carriers + views exhausted the reused context otherwise — bring-up bug #1).

### 3.3 Bring-up bugs and fixes (audit trail)
1. **ctx pool exhaustion** (`GGML_ASSERT(obj_new)` at ggml.c:1854): reused contexts were
   sized without LES headroom → add `n_layer*10` in the shared `ctx_for_buft` estimate.
2. **tensor-count imbalance** (`done_getting_tensors: expected 364, got 445`): the packed
   file has 337 residents + 27 carriers; the 81 exps tensors are intercepted into views.
   Views alias carrier bytes and must **not** increment `n_created`; count balances as
   direct + carriers.
3. **probe false negative**: KV walk started at buffer offset 24 instead of 0.
4. Ours-vs-theirs API drift handled: `n_expert_used_max()`, `llama_file::path()` is a
   method, `select_weight_buft(hparams, tensor, scale_meta, op, list)` (pass nullptr),
   `ctx_for_buft` is a lambda inside `create_tensor` (carriers use their own
   `ctx_key{buft, false}` lookup).

### 3.4 macOS validation of the grafted tree
- `llama-cli` on the packed MiniCPM5 LES file: loads (`LES experts mapped in place:
  27 layers, 160 experts, paged on demand`), generates coherent text (byte-verified
  weights ⇒ correctness carried from the `verify` step).
- Plain-path regression: Qwen3-0.6B Q8_0 90.3 tok/s — unchanged vs 90.6 pre-graft.
- llama-cli in this tree needs `LLAMA_BUILD_SERVER=ON` (cli lives under the server
  guard) and spawns `llama-server`; use `--no-jinja --chat-template chatml`.

## 4. GGUF export (the Qwen4 Q8T LES set)

- Source: `Hugme06/Qwen4-35B-A3B-NVFP4-GGUF` Q8T shards (43,873,845,440 B total).
- Packer: `tools/moe/convert_les_gguf.py pack` — byte-move only (no requant), per-file
  `verify` byte-compares every resident tensor and every expert region.
- **Split handling (our extension to their converter)**: gguf-split shards 2..N carry
  only `split.*` KVs. Added `--arch` / `--n-expert-used` overrides to `pack` and
  `verify` (defaults still work for single-file models). Each shard repacked
  independently and verified; the runtime resolves carrier offsets per file from
  `weights_map` (`llama_moe_region.idx`), so one logical model spans shards.
- Shard contents: **shards 1–4 carry the routed experts** (packed expert-major,
  11/11/11/7 layers); **shards 5–6 have none** (the 21.76 GB SSD-lazy PLE table + the
  remainder) and ship byte-identical under the LES names. `.scale` (F32, 256 per
  family) and `.input_scale` tensors stay resident — the packer only repacks
  `*.weight` family tensors.
- **Published:** `Qwen4-35B-A3B-NVFP4-Q8T-LES-0000{1..6}-of-00006.gguf` in the same
  repo. Shards 1–4 = packed (18,131,357,696 B); shards 5–6 = pass-through.
  Total set: 43,195,579,936 B. LES revision pin:
  `eb38b555e86eac8b0f30cee5c716397e21029f15` (check the final commit after 5–6 upload —
  the pin in `Qwen4Catalog.swift` was taken with 1–4 present; update if 5–6 land in a
  later commit).

## 5. App wiring

- `Qwen4Catalog.swift`: new preset `qwen4-35b-a3b-nvfp4-q8t-les`
  ("Qwen4 35B A3B (NVFP4 · LES stream)"), own `storageDirectoryName`
  (`Qwen4-35B-A3B-NVFP4-Q8T-LES-GGUF`), pinned revision, byte total, file allowlist
  (`…Q8T-LES-%05d-of-00006.gguf`).
- `ModelDownloadCenter.swift`: allowlist + revision-pin branches for the LES preset
  (nested-ternary chain extended; paren balance restored).
- `CodingAssistantService.swift`: before each GGUF load,
  `LESLayoutProbe.declaresLESLayout(at:)` → forces the Metal LRU expert cache to **0**
  for LES files (the cache would duplicate the paged mapping and crowd the budget),
  breadcrumbs `LES layout detected · expert cache disabled …`; Fast-mode toggle now
  cycles Q8T ↔ LES ↔ UD-IQ1_S.
- `AssistantChatComponents.swift`: runtime sheet shows the fast-mode toggle for the
  LES preset row.
- Diagnostics breadcrumbs (earlier commit `e182f16`): `llama_moe_cache` telemetry
  (direct-I/O state, hit rate) captured prefix-filtered (never user content).
- Project regenerated with `xcodegen` (new file picked up).

### 5.1 Runtime build
- `scripts/build_qwen4_runtime.sh` — new `les_patch` variable, applied in
  `fresh_tree`, `check_tree` reverse-check + `src/llama-moe-experts.cpp` presence gate.
- xcframework rebuilt (`build/Qwen4PrismNative/llama.xcframework`); device slice
  exports `create_packed_expert_view`, `llama_moe_experts::from_layout` (verified via
  `nm -gU`), `llama.h` ships the geometry API.
- `ODMiniCPM.xcframework` regenerated via `scripts/bootstrap_minicpm_v47_runtime.py`
  (was deleted in a disk cleanup; fully regenerable).

## 6. Tests

- Focused device suite: `Qwen4SupportTests` + `HFDownloadScopeTests` +
  `ModelStoragePathsTests` + `GGUFPerformanceTuningTests` — **35/35 passed** on the
  physical iPhone (UDID `00008160-000614E01EE8000A`).
- Full regression NOT rerun in this turn (device suite above + macOS loader
  regression only); schedule the full bundle before any TestFlight upload.

## 7. What remains open

1. **Device tok/s validation of the Qwen4 LES preset** — needs the 43.2 GB LES set on
   the phone (app download from HF, or USB pre-stage into
   `Documents/LLMModels/Qwen4-35B-A3B-NVFP4-Q8T-LES-GGUF/`). Watch for:
   `GGUF moe cache` breadcrumbs absent (cache disabled), load gate honoring the LES
   path, and steady tok/s vs the 9.29 baseline.
2. **Full regression suite** before the next TestFlight build.
3. **Update `nvfp4Q8TLESPackedRevision`** if shards 5–6 upload created a newer commit.
4. `MiniCPM5Catalog` could get an LES Q4_K_M preset using the already-published
   `MiniCPM5-15B-A2.5B-Q4_K_M-LES.gguf` (same repo? it lives in the Qwen4 repo — move
   or reference it cross-repo per the download center's rules).
5. Consider `LLAMA_MOE_LOOKAHEAD_*` env plumbing (their prefetch scheduling flags) —
   the in-place graft ports the layout + views, not the lookahead scheduler; the
   scheduler is the next speed stage (their ablation: 1.94×).

## 8. Coordination notes for the auditing agent

- The graft is contained: non-LES files take the identical code path
  (`moe_packed_entry` returns nullptr → passthrough). The only shared-state change is
  the ctx-pool headroom (+n_layer*10 metadata slots — harmless, computed the same way
  for all models).
- `tools/moe/convert_les_gguf.py` was modified in `~/Desktop/llama.cpp-omni`
  (split-shard overrides) — `convert_les_gguf.py.orig` is the pristine copy. That fork
  is tc-mb's; our changes are local-only (do not push there).
- Nothing in `ThirdParty/llama.cpp` was touched; the graft lives only in the
  regenerable `build/qwen4-port/llama.cpp` + the patch file.
- Disk: `/private/tmp/claude-501` (17 GB, sibling Claude session temp) was deleted on
  the user's instruction when both sessions were idle; `build/appstore` and
  `build/MiniCPMNative` were deleted as regenerable (MiniCPMNative rebuilt since).
