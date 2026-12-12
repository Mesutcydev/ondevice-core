# Handoff: Qwen4 LES streamed-experts tier — ship remaining

**Date:** 2026-12-12
**Stopped by user mid-flight:** shards all published; the only remaining step is
**device validation** (pre-stage 43.2 GB to the phone, load, measure tok/s) and
the **full regression suite** before any TestFlight upload.
**Full audit trail of what's done:** `Docs/LES-STREAMED-EXPERTS-REPORT.md`
(implementation + porting bugs + measurements). This handoff is the short version.

## State of the ship (verified working)

| Piece | State |
|---|---|
| LES runtime graft in `build/qwen4-port/llama.cpp` | ✅ committed as `Patches/llama.cpp-b13145-les-inplace.patch`, wired into `scripts/build_qwen4_runtime.sh`, applies clean to pristine `99fd624` |
| xcframework `build/Qwen4PrismNative/llama.xcframework` | ✅ rebuilt with graft (symbols verified via `nm`) |
| `ODMiniCPM.xcframework` | ✅ regenerated via `scripts/bootstrap_minicpm_v47_runtime.py` |
| App builds | ✅ `xcodebuild build` exit 0; focused device suite 35/35 |
| LES GGUF published | ✅ `Hugme06/Qwen4-35B-A3B-NVFP4-GGUF` — `Qwen4-35B-A3B-NVFP4-Q8T-LES-0000{1..6}-of-00006.gguf`, total 43,874,603,712 B. Final commit `b50fdb3f2ae4f188b42e325f92dcd30e642206e6` |
| Catalog pin | ✅ `nvfp4Q8TLESPackedRevision = "b50fdb3f…"` (committed `ef3dcc4`) |
| Mac copies of the LES set | ✅ `build/les-pack/les-hf/` (all 6 shards, exact sizes verified) |

## Remaining steps (in order)

### 1. Pre-stage the LES set to the phone (USB, ~25 min for 43.2 GB)

```bash
# Target: Documents/LLMModels/Qwen4-35B-A3B-NVFP4-Q8T-LES-GGUF/ in TokenAI's container
xcrun devicectl device copy to \
  --device 00008160-000614E01EE8000A \
  --domain-type appDataContainer \
  --domain-identifier com.token.TokenAI \
  --destination "Documents/LLMModels/Qwen4-35B-A3B-NVFP4-Q8T-LES-GGUF" \
  --source /Users/m/Desktop/OnDeviceMax/build/les-pack/les-hf
```

- **Blocked 2026-12-12:** the phone (256 GB) had 2.8 GB free (+~12.9 GB purgeable).
  The LES set needs 43.9 GB. The user chose to KEEP the plain Qwen4 NVFP4 set (41 GB),
  so free ~44 GB elsewhere on the phone first. Check with
  `ideviceinfo -n -u <udid> -q com.apple.disk_usage` (`AmountDataAvailable`).
- The phone must be connected + unlocked (UDID above = xoxo7, iPhone 18 Pro Max 12 GB).
- `devicectl` global flags must come BEFORE the subcommand; app args need `--`.
- Right syntax: `xcrun devicectl device info files --device <id> --domain-type appDataContainer --domain-identifier com.token.TokenAI --subdirectory "Documents/LLMModels/Qwen4-35B-A3B-NVFP4-Q8T-LES-GGUF"` to verify sizes after the copy.
- Alternative to USB: the in-app Download Center (43.2 GB over Wi-Fi, slow).

### 2. Device validation (user-operated app)

1. Install the current dev build (already installed by the test run; reinstall
   any time via `xcodebuild build … -destination 'id=00008160-000614E01EE8000A'
   -derivedDataPath build/test-dd -allowProvisioningUpdates` + `devicectl device install app`).
2. In the app: select **Qwen4 35B A3B (NVFP4 · LES stream)** (`qwen4-35b-a3b-nvfp4-q8t-les`
   preset — the pre-staged directory is picked up directly, no download).
3. Send the probe prompts used for the 139 baseline ("Write a short Python
   function…" + the long one). Expected evidence in the in-app diagnostics:
   - breadcrumb `LES layout detected · expert cache disabled (experts page in on demand)`
     from `CodingAssistantService` (the `LESLayoutProbe` hit);
   - llama log `LES experts mapped in place (no slot bank)` — visible via the
     app's log mirror / diagnostics export (`GGUF moe cache` telemetry lines from
     commit `e182f16` should NOT keep coming, because the cache is off);
   - `moeCacheMB=0` in the GGUF context breadcrumb;
   - tok/s vs the 9.29 baseline. MiniCPM5 control: LES ran 8.7–10.3 where plain
     could not load at all on this phone.
4. Thermal note: let the phone cool between runs (139 measured 9.29 tok/s at
   nominal; throttled runs read much lower).

### 3. Full regression + TestFlight (only if the user asks)

- Full device bundle (1032 tests, flaky suites excluded per the release skill),
  then the standard ship flow (`scripts/build_appstore.sh --enable-pcc --qwen4`,
  gate, upload, 15-locale notes — no TensorFold mention).
- Next build number: 140 on the 2.6.2 train (139 is last).

### 4. Optional follow-ups

- MiniCPM5 LES preset: `MiniCPM5-15B-A2.5B-Q4_K_M-LES.gguf` already published in the
  Qwen4 repo (commit `69863ea`); add a catalog preset if wanted.
- Lookahead prefetch scheduler (`LLAMA_MOE_LOOKAHEAD_*` env knobs) — the next speed
  stage (their ablation: 1.94×). NOT in the graft (loader/views only).
- DSpark speculative sampling (merged upstream) — would route through the dormant
  MTP sidecar; the shim's `tokai_spec_draft()` still returns 0 by design.

## Gotchas (hard-won this session)

- **Disk**: 460 GB volume; frees by deleting the sibling session's temp
  (`/private/tmp/claude-501`, 17 GB — user authorized deleting it when idle),
  `build/appstore`, `build/test-dd`. A full disk silently corrupts downloads —
  verify byte counts against `x-linked-size` before packing.
- **Context pool**: reused ggml contexts need `+ n_layer*10` metadata slots for
  carriers + views (see the report's §3.3).
- **Tensor counting**: views alias carrier bytes and must not increment
  `n_created`; the count balances as direct + carriers.
- **Probe offset**: the GGUF KV walk starts at buffer offset 0 (buffer read
  begins at file offset 24).
- **Converter splits**: shards 2..N have no `general.architecture` — our local
  converter fork takes `--arch qwen4exp --n-expert-used 8` (`~/Desktop/llama.cpp-omni`,
  with `.orig` backup). NEVER `llama-quantize --les-experts` (broken per their docs).
- **Scale tensors**: `.scale` (F32, 256 = one per expert) + `.input_scale` stay
  resident in the packed file; the views fall through to the normal scale
  attachment in `create_tensor`.
- **GGUFReader `r+` mode + full disk** = garbage reshapes — always pack with space.
- **devicectl**: global flags before subcommand; `-l` collisions with app args —
  use `--` separator; `--console` for stdout streaming.
- The load path in the app forces `moeCacheBytes = 0` when the probe fires — if a
  future "expert cache not active" report confuses anyone, this is by design for LES.

## Key references

- Report (everything, including measurements): `Docs/LES-STREAMED-EXPERTS-REPORT.md`
- Skill (runnable procedures): `les-streamed-experts` (skill_view)
- Patch: `Patches/llama.cpp-b13145-les-inplace.patch`; build wiring: `scripts/build_qwen4_runtime.sh`
- Catalog: `IOSLocalLLM/Models/Qwen4Catalog.swift` (`nvfp4Q8TLES*` constants)
- Phone: UDID `00008160-000614E01EE8000A` (xoxo7, iPhone 18 Pro Max, 12 GB)
- HF: `Hugme06/Qwen4-35B-A3B-NVFP4-GGUF` @ `b50fdb3f…`
