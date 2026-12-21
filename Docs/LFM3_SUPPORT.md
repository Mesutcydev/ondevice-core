# LFM3 experimental support

Liquid AI released LFM3 on October 27, 2026. Token AI's experimental build
adds the publisher's LFM3 1.7B text model and LFM3 VL 2B image model, both in
QAD Q4_0 GGUF. The vision download also contains the matching Q8_0 projector.
The app sizes the runtime context at load: it starts from 4,096 tokens and
doubles while the model was trained for the larger window, the device tier
allows it (16,384 on 12 GB phones, 8,192 otherwise) and the extra KV cache
fits a quarter of the memory left after load headroom. LFM3's KV costs about
22 KB per token (11 attention layers of 4 KV heads; read from the GGUF
header), so it gets the full tier window, while a 4B model at 147 KB per token
stops at 8,192. The model's 128K trained context is never allocated. The
existing residency, memory, cancellation, and thermal controls still apply.

The normal build continues to use llama.cpp b11558. LFM3 requires b11938, so
the experimental framework is built separately and the catalog is hidden
unless the build explicitly opts in. A normal build refuses LFM3 selections
before unloading the current model, including when an experimental download
is still present on disk. Assistant tools use LFM3's native
`<tool_call><function=…>` format: the system turn ends with schemas for the
app tools in Liquid's `tool_to_json` layout, and results return in the `tool`
role. GitHub repository tools are listed by the existing prose catalog rather
than as schemas, because their 22 schemas and the GitHub contract overflowed
the 4K window. File text arguments (`content`, `oldText`, `newText`) keep
their whitespace exactly. As in Liquid's parser, a reply may answer before its
call; the call runs only when calls end the reply outside Markdown code, and
the answer text stays visible. Without a saved per-model profile, LFM3 chat
samples with the model card's values (temperature 0.1, top-k 50, repeat
penalty 1.1 over the last 64 tokens). Until 2026-11-29 the bridge passed a
penalty window of -1, which `llama_sampler_init_penalties` treats as
disabled, so no GGUF chat had a repetition penalty. A Mac replay that day
(LFM3-Omni 2B Q4_0, "Create a pagoda garden in a single HTML file", b11960)
shows what a longer reply budget cannot fix: the model either returns a
small complete page in 450-600 tokens (thinking on, or some seeds at
temperature 0.7) or repeats CSS rules until the budget ends, at 3,072 and at
8,192 tokens, with the penalty off, on, or over the whole context. LFM3-Omni-2B (Q4_0 with the Q8_0 projector) is offered only
in `LFM3_OMNI` builds. It answers about images through the LFM3 VL path and
about videos (frames plus soundtrack) through `OmniVideoInput.swift`, a port of
b11960's mtmd-helper video reader to AVFoundation; see `Docs/LFM3_OMNI_PLAN.md`.
Optional DFlash2 speculative-decoding drafters (`LiquidAI/LFM3-1.7B-DFlash2-GGUF`
and `LiquidAI/LFM3-VL-2B-DFlash2-GGUF`, Q4_0 with Q8_0 selector tables, ~232 MB
each) download into `Documents/Drafters/` as `.utility` companion packs and
accelerate LFM3 1.7B and LFM3 VL 2B on Metal using `llama.cpp` b13145's
`draft-dflash2` driver with lossless verification (greedy match or rejection
sampling) and exact shortconv rollback (`draft_n_max=7` / `n_rs_seq=8` on iOS to stay on one 8-row Metal MMA tile; `15` / `16` on Mac Catalyst), injecting only the verified prefix; see `Docs/LFM3_DFLASH2_AUDIT.md`.
LFM3 audio and d1 models are not implemented.

## Experimental build

The following commands prepare a separate framework without replacing the
normal one. A Mac Catalyst experiment additionally needs `--with-catalyst`
on the bootstrap command. Model weights are not included in the repository.

```bash
python3 scripts/bootstrap_lfm3_runtime.py
xcodegen generate
xcodebuild -workspace TokenAI.xcworkspace -scheme TokenAI \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO \
  -derivedDataPath "$PWD/build/LFM3Native/DerivedData" \
  ONDEVICE_LFM3_SWIFT_FLAG=LFM3_EXPERIMENTAL \
  "ONDEVICE_LLAMA_FRAMEWORK_DIR=$PWD/build/LFM3Native" \
  "ONDEVICE_LLAMA_SOURCE=$PWD/build/LFM3Native/cache/llama.cpp-19cce6919992fdffd92e0ac152caaf1e2b8f254e" \
  build-for-testing
```

LFM3-Omni needs llama.cpp b11960. `python3 scripts/bootstrap_lfm3_omni_runtime.py`
prepares it in `build/LFM3OmniNative` and leaves `build/LFM3Native` (b11938)
untouched. To build against it, use the same command with
`-derivedDataPath "$PWD/build/LFM3OmniNative/DerivedData"`,
`"ONDEVICE_LLAMA_FRAMEWORK_DIR=$PWD/build/LFM3OmniNative"` and
`"ONDEVICE_LLAMA_SOURCE=$PWD/build/LFM3OmniNative/cache/llama.cpp-8642541b255bfb5dc39cd351a178be09013a55d6"`
and `ONDEVICE_LFM3_OMNI_SWIFT_FLAG=LFM3_OMNI`. The pre-build check requires that
flag with the b11960 folder and refuses it with any other, because the Omni
code calls b11960-only mtmd API. Switching back is the original command. The rollout is in `Docs/LFM3_OMNI_PLAN.md`.

The separate DerivedData directory prevents Xcode from reusing a module built
against the normal framework's headers. The build checks that the experimental
framework and headers match the pinned revision. Download the models explicitly
from Models in the experimental app.
Liquid's LFM Open License v1.0 applies, including its commercial revenue
condition; the model cards and licenses are downloaded with the artifacts.

## Verification and release gate

The model-free host checks run through `scripts/test_minicpm_v47.sh` and
`scripts/test_minicpm_v47.sh --lfm3-experimental`; they
cover LFM3 artifacts, prompt formatting, the disabled-build guard, and the
existing MiniCPM and GGUF contracts. The release must additionally verify on
a physical iPhone: LFM3 text and repeated Lens requests, model switching and
cancellation, memory/thermal behavior, and existing GGUF chat, vision, and
classifier models against b11938. A successful macOS inference or simulator
fixture does not establish those device behaviors. Keep the normal runtime
and catalog default unchanged until those checks pass.
