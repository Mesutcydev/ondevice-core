# Third-party notices

The top-level MIT license covers original iOS Local LLM code and documentation. It
does not replace the licenses of the components below.

## Source included in this repository

| Component | Location | License |
| --- | --- | --- |
| FastVLM sample implementation | `IOSLocalLLM/Services/FastVLM.swift` | [Apple Sample Code License](LICENSES/Apple-Sample-Code-License.txt) |
| MLX Stable Diffusion implementation | `IOSLocalLLM/Vendor/StableDiffusion/` | [MIT](IOSLocalLLM/Vendor/StableDiffusion/LICENSE) |
| CMU Pronouncing Dictionary | `IOSLocalLLM/Resources/Voice/cmudict.txt` | [CMUdict license](IOSLocalLLM/Resources/Voice/LICENSE) |
| thinking-orbs adaptations | `Packages/VoiceAgentOrb/` | [MIT](ThirdParty/thinking-orbs/LICENSE) |
| Edge0 native foundation | `IOSLocalLLM/Services/Runtime/Edge0/` | MIT (original Swift implementation) |
| Apple Core AI model runtime | `Packages/coreai-models/` | [BSD-3-Clause](LICENSES/CoreAI-Models-BSD-3-Clause.txt) |
| OpenMono typeface (Regular/Medium/SemiBold/Bold) | `IOSLocalLLM/Fonts/` | [SIL OFL 1.1](LICENSES/OpenMono-SIL-OFL-1.1.txt) |
| LobeHub AI model & provider SVG icons (`@lobehub/icons-static-svg` 1.107.0; `qwen-color.svg` from 1.50.0) | `Packages/OnDeviceUI/Sources/OnDeviceUI/Resources/DesignAssets.xcassets/ModelBrands/` | [MIT](LICENSES/LobeHub-Icons-MIT.txt) (trademarks remain property of their respective owners) |
| LocalMCPKit (vzrmcp Streamable HTTP MCP client & Bonjour discovery) | `Packages/LocalMCPKit/` | [MIT](Packages/LocalMCPKit/LICENSE) |
| lfm3-metal engine (modified) & draft vocab | `IOSLocalLLM/Services/LiquidMetal/lfm.h`, `lfm.mm`, `lfm.metal`, `lfm_convert.mm`, `vision.h`; `IOSLocalLLM/Resources/LFM3DraftVocab.bin` | [LFM Open License v1.0](LICENSES/LFM3-Metal-LFM-Open-1.0.txt) (commercial revenue threshold applies; not MIT) |
| Supertonic Swift pipeline adaptation | `IOSLocalLLM/Services/Voice/SupertonicPipeline.swift` | [MIT](LICENSES/Supertonic-MIT.txt) |
| onnx-asr TDT decoding adaptation | `IOSLocalLLM/Services/Voice/ParakeetTranscriber.swift` | [MIT](LICENSES/onnx-asr-MIT.txt) |
| soniqo/speech-core Nemotron ASR port | `IOSLocalLLM/Services/Voice/NemotronTranscriber.swift` | [Apache-2.0](LICENSES/Apache-2.0.txt) |
| llama.cpp b13145 LES & Qwen4 patches | `Patches/llama.cpp-b13145-les-inplace.patch`, `Patches/llama.cpp-b13145-qwen4-perf.patch` | MIT (includes grafted `tc-mb/llama.cpp-omni` and upstream `ggml-org/llama.cpp` PRs) |

The MIT license for iOS Local LLM applies only to original project code and
documentation. It does not replace or override third-party licenses, including
non-MIT terms such as LFM Open License v1.0, BSD-3-Clause, SIL OFL 1.1,
Apache-2.0, Apple Sample Code License, and CMUdict.

## Evaluated upstream reference (no source copied)

The native Edge0 storage/MoE foundation under
`IOSLocalLLM/Services/Runtime/Edge0/` was written as an original Swift
implementation after studying the public Edge0 reference. No Python source
was copied into this repository; the tensor names, quantization constants,
and math order below are interface facts of the published checkpoint.

| Component | Upstream | Commit | License |
| --- | --- | --- | --- |
| Edge0 reference runtime | <https://github.com/Edge0-AI/Edge0> | `0700e6532f45e0d0d99e9c588d7d8cd240538ea0`, `fb4cd2c49ebe22bb230e1451ecb8fb4957ca62e6` | Apache-2.0 |
| Edge0 iOS contiguous expert layout (interface reference only) | <https://github.com/Edge0-AI/Edge0/tree/af5cd15e6b85c32ada9d23b4ba7b3c73b3661a94/ios> | `af5cd15e6b85c32ada9d23b4ba7b3c73b3661a94` | Apache-2.0 |
| Edge0-8B checkpoint and Recover-LoRA (metadata inspected only; downloaded by the app) | <https://huggingface.co/Edge0/Edge0-8B-A1B-preview> | `cadc35c7059469fad8569a63ce6c851172bbca61` | See model card |

See `IOSLocalLLM/Services/Runtime/Edge0/` (in particular
`Edge0QuantizedLinear.swift` and `Edge0ExpertMath.swift`) for the tensor
naming, quantization layout, and MLX primitives used.

The 35B repacked importer, on-device repacker, and `scripts/repack_edge0_35b.py` are original MIT
implementations of the published expert byte layout; no upstream Swift,
Metal, or Python source is copied. Conversion changes storage order only.
The model and adapters remain separately licensed and outside Git.

## Git submodules

| Component | Upstream | License |
| --- | --- | --- |
| llama.cpp | <https://github.com/ggml-org/llama.cpp> | MIT |
| whisper.cpp | <https://github.com/ggerganov/whisper.cpp> (1.8.4 submodule; optional v1.9.5 `d1be6fd` runtime from `scripts/bootstrap_whisper_runtime.py`, same MIT LICENSE) | MIT |

Each submodule retains its upstream notices and license.

## Direct package dependencies

iOS Local LLM resolves these dependencies through Swift Package Manager or
CocoaPods. Their source and license files are not copied into this repository.

| Dependency | Source | License |
| --- | --- | --- |
| MLX Swift (PrismML fork) | <https://github.com/PrismML-Eng/mlx-swift> | MIT |
| MLX Swift LM | <https://github.com/ml-explore/mlx-swift-lm> | MIT |
| swift-transformers-mlx | <https://github.com/DePasqualeOrg/swift-transformers-mlx> | MIT |
| Swift Transformers | <https://github.com/huggingface/swift-transformers> | [Apache-2.0](LICENSES/Apache-2.0.txt) |
| XGrammar | <https://github.com/mlc-ai/xgrammar> | [Apache-2.0](LICENSES/Apache-2.0.txt) ([NOTICE](LICENSES/XGrammar-NOTICE.txt)) |
| Swift Argument Parser | <https://github.com/apple/swift-argument-parser> | [Apache-2.0](LICENSES/Apache-2.0.txt) |
| ONNX Runtime | <https://github.com/microsoft/onnxruntime> | MIT |

Transitive packages are recorded in `Package.resolved` and retain their own
licenses in their source distributions. The source-distribution inventory is
also recorded in [SBOM.spdx.json](SBOM.spdx.json). The shared Apache-2.0 text
and required notices for SwiftASN1, SwiftCrypto, SwiftNIO, and XGrammar are in
`LICENSES/`; `project.yml` bundles this notice file and that directory into the
release app.

The optional TurboQuant cache integration uses MLX Swift LM **3.32.3**
(`3b339ad6e3b3f44c8121ecff5131c7fd55e075e6`) and the PrismML MLX Swift
upstream-0.32.3 merge (`2a673fa8324ca9900f37445db1f66f4400e4af15`), both MIT.
Their upstream licenses remain in the package distributions. No Samsung
LittleBit/LittleBit-2 source or checkpoint is included. Its official reference
implementation is CC BY-NC 4.0; the app only recognizes incompatible checkpoint
metadata and reports that a factorized runtime is required.

## Models and generated artifacts not included

### MiniCPM V 4.7 vision models

The library offers optional, user-initiated downloads from OpenBMB. Both pinned
GGUF repositories declare Apache-2.0. Full license texts and the corresponding
publisher model cards are preserved under `LICENSES/Models/`.

| Optional model source | Pinned revision | License |
| --- | --- | --- |
| [MiniCPM-V-4.7-1B-gguf](https://huggingface.co/openbmb/MiniCPM-V-4.7-1B-gguf) | `6c2f4cb8bde51a00247e11003bbf66ca7c4f9249` | Apache-2.0 |
| [MiniCPM-V-4.7-35B-A3B-gguf](https://huggingface.co/openbmb/MiniCPM-V-4.7-35B-A3B-gguf) | `1e04eae556a075a1e78808a50266ed0b11de9bf1` | Apache-2.0 |

The isolated 35B runtime uses [OpenBMB/llama.cpp-omni](https://github.com/OpenBMB/llama.cpp-omni)
at `0b74404c9b3dfe2c6b11aebe0dd58fc23f133ee2` under MIT. The bootstrap checks
archive SHA-256 `5dcdd70ce6f9d583eac0f1b142311cb1d057ba83729fd581ecff692ee19436c9`.
Its MIT license, JSON for Modern C++ MIT notice, and stb_image/miniaudio
license texts are preserved as `LICENSES/MiniCPM-LES-*`. The generated
`ODMiniCPM.xcframework` and source cache remain outside Git.

`Native/MiniCPMV47` and the Swift artifact preparer are original MIT integration
code. The preparer reorganizes the official model's unchanged Q3_K expert bytes;
it does not reduce top-eight routing or use community checkpoint conversions.
The [OpenBMB app](https://github.com/OpenBMB/MiniCPM-V-Apps/tree/68f53d67a418dd6444659c39005dd5cc4097071c)
was inspected as a deployment reference; its implementation is not copied.
See [the support audit](Docs/MINICPM_V47_SUPPORT_AUDIT_2026-10-13.md) for the
artifact contract and validation. Model weights and prepared packs are excluded
from the public source distribution.

### Portable classifier catalog (October 12, 2026)

The owner's local classifier app was audited as an integration reference.
The catalog and native interfaces inform original Token AI adapters;
its owner-supplied native bootstrap recipe is adapted in
`scripts/bootstrap_classifier_runtime.py`. See
[the audit](Docs/CLASSIFIER_APP_AUDIT_2026-10-12.md) for scope and validation.

At the owner's request on October 16, 2026, the procedural SwiftUI machine,
paper ticket and print animation from that owner-supplied app were adapted in
`IOSLocalLLM/Views/Classifiers/`. The surrounding controls use Token AI's
design system and shared classifier runtime. No additional third-party assets,
fonts, dependencies or model weights were imported. Source snapshot hashes and
the integration boundary are recorded in
[the print integration record](Docs/CLASSIFIER_PRINT_INTEGRATION.md).

The shared llama.cpp runtime is pinned to **b11558**, commit
`c83f3058b6f876f2f7e6ccbada858b2446860c85` (MIT). Its full notice is in
`LICENSES/Llama-b11558-MIT.txt`. The runtime's hash helpers retain the xxHash
BSD-2-Clause, rotate-bits MIT, and public-domain SHA notices under `LICENSES/`.
The generated framework and downloaded source archive remain outside Git.

The opt-in LFM3 experiment uses a separate shared-runtime build of llama.cpp
**b11938**, commit `19cce6919992fdffd92e0ac152caaf1e2b8f254e` (MIT;
[license](LICENSES/Llama-b11938-MIT.txt)). It does not replace the normal
b11558 runtime. Its build recipe verifies the upstream source and release
archive checksums. Existing model, Lens, and classifier behavior must be
revalidated before this experimental runtime becomes the default.

LFM3-Omni builds use llama.cpp **b11960**, commit
`8642541b255bfb5dc39cd351a178be09013a55d6` (MIT;
[license](LICENSES/Llama-b11960-MIT.txt)), prepared the same way beside b11938.

LFM3 1.7B text chat with its DFlash2 drafter runs on Liquid AI's own Metal engine
on iPhones with an A19 or newer, and on llama.cpp everywhere else. The engine is
[`Liquid4All/lfm3-metal`](https://github.com/Liquid4All/lfm3-metal), commit
`2ac2333bb1f6509d193813f2d3620618c7a16dfc`, copyright Liquid AI, Inc.,
[LFM Open License v1.0](LICENSES/LFM3-Metal-LFM-Open-1.0.txt), in
`IOSLocalLLM/Services/LiquidMetal`. `lfm.h`, `lfm.mm` and `lfm.metal` are modified
(stated at the top of each file), `vision.h` is unmodified, `lfm_convert.mm` is
derived from its `lfm.py`, and `IOSLocalLLM/Resources/LFM3DraftVocab.bin` from its
`token_freq_mix.npy`. This license's commercial grant does not cover legal entities
at or above $10 million in annual revenue, so anyone who redistributes or reuses
this directory must meet that condition themselves; the project's MIT license does
not apply to it.

| Optional LFM3 download | Pinned revision | Model license |
| --- | --- | --- |
| [LFM3 1.7B GGUF](https://huggingface.co/LiquidAI/LFM3-1.7B-GGUF) | `b3f2ae5d73cd3c91bf40e8ba752c648aa05dffdf` | [LFM Open License v1.0](LICENSES/Models/LiquidAI--LFM3-1.7B-GGUF/LICENSE) |
| [LFM3 1.7B DFlash2 GGUF](https://huggingface.co/LiquidAI/LFM3-1.7B-DFlash2-GGUF) | `d061c25fbbc1c516a1e0ff077e0195bf860d2277` | [LFM Open License v1.0](LICENSES/Models/LiquidAI--LFM3-1.7B-DFlash2-GGUF/LICENSE) |
| [LFM3 VL 2B GGUF](https://huggingface.co/LiquidAI/LFM3-VL-2B-GGUF) | `7c3b4a43c9023e80bf234fec5e826a3365c8dda8` | [LFM Open License v1.0](LICENSES/Models/LiquidAI--LFM3-VL-2B-GGUF/LICENSE) |
| [LFM3 VL 2B DFlash2 GGUF](https://huggingface.co/LiquidAI/LFM3-VL-2B-DFlash2-GGUF) | `029d22bdaef815fd6ec44e9a6b01521b947a1729` | [LFM Open License v1.0](LICENSES/Models/LiquidAI--LFM3-VL-2B-DFlash2-GGUF/LICENSE) |
| [LFM3 Omni 2B GGUF](https://huggingface.co/LiquidAI/LFM3-Omni-2B-GGUF) | `3d29af2ad166f8299c2d820937e47dc0add20ffc` | [LFM Open License v1.0](LICENSES/Models/LiquidAI--LFM3-Omni-2B-GGUF/LICENSE) |

These downloads include the publisher's license and model card. The license
permits redistribution subject to its conditions and limits the commercial
grant for legal entities meeting its $10 million annual-revenue threshold.
Neither model weights nor the projector are included in this repository.

| Optional conversion | Pinned revision | Model license |
| --- | --- | --- |
| [Julia-1 GGUF](https://huggingface.co/ggml-org/Julia-1-GGUF) | `16fee17949206fbf58da9347daea44d792a81211` | Apache-2.0; mmBERT-small base MIT |
| [Laya English GGUF](https://huggingface.co/ggml-org/laya-GGUF) | `22265007700297ba9e128297e82540cf28c5d7d4` | Apache-2.0 |
| [Laya Multilingual Core ML](https://huggingface.co/FluidInference/laya-coreml) | `7b8d7a2b7e28e746c6ecaad44bbcd5cf251a4fcc` | Apache-2.0; mmBERT-base MIT |
| [Laya English Core ML](https://huggingface.co/FluidInference/laya-english-coreml) | `78c0b0e5054eb5804c72080016227d4f3b0bd08d` | Apache-2.0 |
| [FastViT T8](https://huggingface.co/apple/coreml-FastViT-T8) | `b42811edaa9f7ca6d79eeada204227704484c881` | Apple Sample Code License |
| [FastViT MA36](https://huggingface.co/apple/coreml-FastViT-MA36) | `29f9a1fa017169eb29bdfe3747cfcfcd88a0e03e` | Apple Sample Code License |

Publisher license/notice files fetched at these exact revisions are preserved
under `LICENSES/Models/`. GGUF downloads retain the publisher's model card and
receive the bundled full Apache-2.0 text and `LICENSES/mmBERT-MIT.txt` for Julia's
base. Each installed pack records its source revision and model notice. These
model weights are downloaded only by explicit user action and are excluded from
Git. MobileViT research-only exports are not added to this product catalog.

Downloaded language, vision, speech, and image-generation models are separate
works. Their license is shown in the model catalog or at the download source.
Do not assume that a model is open source merely because its loader is.

The Core AI catalog also links to these complete, user-downloaded conversions
(audited 2026-09-30; exact Hugging Face commit revisions are pinned in
`IOSLocalLLM/Models/CoreAIZooCatalog.swift`; no weights are included here):

| Conversion source | Upstream model | License |
| --- | --- | --- |
| [Qwen3 1.7B official-recipe iOS GPU](https://huggingface.co/mlboydaisuke/qwen3-1.7b-CoreAI-official) | Qwen/Qwen3-1.7B | Apache-2.0 |
| [Qwen2.5 0.5B Instruct](https://huggingface.co/kevinqz/Qwen2.5-0.5B-Instruct-CoreAI) | Qwen/Qwen2.5-0.5B-Instruct | Apache-2.0 |
| [Qwen2.5 Coder 0.5B Instruct](https://huggingface.co/kevinqz/Qwen2.5-Coder-0.5B-Instruct-CoreAI) | Qwen/Qwen2.5-Coder-0.5B-Instruct | Apache-2.0 |
| [Qwen2.5 Math 1.5B Instruct](https://huggingface.co/kevinqz/Qwen2.5-Math-1.5B-Instruct-CoreAI) | Qwen/Qwen2.5-Math-1.5B-Instruct | Apache-2.0 |
| [Qwen2.5 1.5B Instruct](https://huggingface.co/kevinqz/Qwen2.5-1.5B-Instruct-CoreAI) | Qwen/Qwen2.5-1.5B-Instruct | Apache-2.0 |
| [MiniCPM5 2B](https://huggingface.co/mlboydaisuke/MiniCPM5-2B-CoreAI) | openbmb/MiniCPM5-2B | Apache-2.0 |
| [Granite 4.0 H 350M](https://huggingface.co/aether-models/granite-4.0-h-350m) | ibm-granite/granite-4.0-h-350m | Apache-2.0 |
| [Qwen3 1.7B](https://huggingface.co/aether-models/qwen3-1.7b) | Qwen/Qwen3-1.7B | Apache-2.0 |
| [Granite 4.0 1B](https://huggingface.co/aether-models/granite-4.0-1b) | ibm-granite/granite-4.0-1b | Apache-2.0 |
| [EuroLLM 1.7B Instruct](https://huggingface.co/aether-models/eurollm-1.7b-instruct) | utter-project/EuroLLM-1.7B-Instruct | Apache-2.0 |
| [SmolLM3 3B](https://huggingface.co/aether-models/smollm3-3b) | HuggingFaceTB/SmolLM3-3B | Apache-2.0 |
| [Qwen3 4B Instruct 2507](https://huggingface.co/aether-models/qwen3-4b-instruct-2507) | Qwen/Qwen3-4B-Instruct-2507 | Apache-2.0 |
| [Julia 1 (Mac Core AI)](https://huggingface.co/mlboydaisuke/Julia-1-CoreAI) | SupersonicLabs/Julia-1; jhu-clsp/mmBERT-small base | Apache-2.0; base MIT |
| [Laya Multilingual](https://huggingface.co/mlboydaisuke/Laya-Multilingual-CoreAI) | convaiinnovations/laya; jhu-clsp/mmBERT-base base | Apache-2.0; base MIT |
| [FastContext 1.0 4B](https://huggingface.co/mlboydaisuke/FastContext-1.0-4B-CoreAI) | microsoft/FastContext-1.0-4B-SFT | MIT |
| [Youtu LLM 2B](https://huggingface.co/mlboydaisuke/Youtu-LLM-2B-CoreAI) | tencent/Youtu-LLM-2B | Youtu Community License; European Union use restriction |

See [the September 30 audit](Docs/COREAI_MODEL_AUDIT_2026-09-30.md) for selected
subtrees, conversion/source revisions, compatibility limits and deferred models.
The existing [Apache-2.0 text](LICENSES/Apache-2.0.txt) remains bundled. Downloaded
model files retain their upstream licenses and notices; a catalog entry does
not extend this project's MIT license to a checkpoint. The MatchRater-compatible
Core ML bridge contains original integration code and no private assets or
copied private implementations.

The following are deliberately excluded from Git:

- Apple FastVLM weights and derived Core ML artifacts (Apple Machine Learning
  Research Model License; research use only)
- SmolVLM GGUF weights
- KittenTTS, Kokoro, and Silero compiled model artifacts
- Generated llama.cpp and whisper.cpp XCFrameworks
- CocoaPods, Ruby bundles, archives, installers, and signing material

Anyone redistributing a build is responsible for reviewing and satisfying the
licenses of every model and binary they add.

## User-supplied app identity

The silver eye artwork used by `AppIcon`, `AppIconPreview`, `AppLogo`, and
`app_logo_small` was supplied by the project owner on 2026-09-05 for use as
this app's logo (attachment `codex-clipboard-7b8490cb-ee90-4ba0-97ef-adbed371f831.png`).
The app assets are resized copies of that artwork. This provenance note does
not assign a third-party license or extend the source-code MIT license to it.

## Bundled voice activity detector (sideload binary only)

The IPA includes the MIT-licensed FluidInference Core ML conversion of Silero VAD:
<https://huggingface.co/FluidInference/silero-vad-coreml/tree/b419383c55c110e2c9271fa6ee0ea83d03c70d96/silero_vad.mlmodelc>.
The bundled weight SHA-256 is `45846d0738d3bf5e4b6e9e7d2fddda7b1ad07da33d473f0405e51d3b6c4c11a9`, verified against that revision.
See `LICENSES/Silero-VAD-MIT.txt` for the upstream Silero Team notice.
This compiled model stays outside Git. Large chat, vision, and speech models
are downloaded separately by the app.

## Supertonic 3 text-to-speech (downloaded on request)

`IOSLocalLLM/Services/Voice/SupertonicPipeline.swift` adapts the MIT-licensed
Swift reference implementation from
<https://github.com/supertone-inc/supertonic> (`swift/Sources/Helper.swift` at
`1e9799e964ea4c0dad7cde993b65c3c813a7b373`, Copyright 2025 Supertone Inc.;
see `LICENSES/Supertonic-MIT.txt`). It was changed to flat tensors, batch size
one, and an NLTokenizer sentence chunker.

The Supertonic 3 weights are not in Git or the IPA. When the user chooses the
voice, the app downloads them from
<https://huggingface.co/Supertone/supertonic-3/tree/3cadd1ee6394adea1bd021217a0e650ede09a323>
(`onnx/`, `voice_styles/`, `LICENSE`). They are licensed under the OpenRAIL-M
license in `LICENSES/Models/Supertone--supertonic-3/LICENSE`, including the
use-based restrictions in its Attachment A, which apply to every use of the
model in this app.

## Paradee-8M text-to-speech (downloaded on request)

The Paradee-8M v1.2 weights (Sahil Mahendrakar; Apache-2.0, distilled from
Kokoro-82M) are not in Git or the IPA. When the user chooses the voice, the
app downloads `onnx/paradee_int8.onnx`, `config.json` and `LICENSE` from
<https://huggingface.co/sahilmahendrakar/Paradee-8M-v1.2/tree/ed2934d4df8a4fd891e29584c5e1104649409765>.
The license is in `LICENSES/Models/sahilmahendrakar--Paradee-8M-v1.2/LICENSE`.

## Parakeet TDT 0.6B v3 speech-to-text (downloaded on request)

Parakeet TDT 0.6B v3 is by NVIDIA and licensed under CC BY 4.0
(<https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3>). When the user
chooses it, the app downloads the int8 ONNX export
<https://huggingface.co/istupakov/parakeet-tdt-0.6b-v3-onnx/tree/8f23f0c03c8761650bdb5b40aaf3e40d2c15f1ce>
(`nemo128.onnx`, `encoder-model.int8.onnx`, `decoder_joint-model.int8.onnx`,
`vocab.txt`); nothing is in Git or the IPA. Attribution is in
`LICENSES/Models/istupakov--parakeet-tdt-0.6b-v3-onnx/LICENSE`.

`IOSLocalLLM/Services/Voice/ParakeetTranscriber.swift` follows the greedy
token-and-duration decoding loop of onnx-asr
(<https://github.com/istupakov/onnx-asr> at `a2fd7530c01a78727422e592bc67ab98d96a9697`, MIT; see
`LICENSES/onnx-asr-MIT.txt`).

## Nemotron 3.5 ASR speech-to-text (downloaded on request)

Licensed by NVIDIA Corporation under the NVIDIA Open Model License
(<https://www.nvidia.com/en-us/agreements/enterprise-software/nvidia-open-model-license/>).
When the user chooses it, the app downloads Soniqo's int8 ONNX export
<https://huggingface.co/soniqo/Nemotron-3.5-ASR-Streaming-Multilingual-0.6B-ONNX-INT8/tree/1ce4daedd303e01d4e603634a72c28562f1a6855>
(`encoder.onnx`, `decoder.onnx(.data)`, `joint.onnx(.data)`, `vocab.json`,
`languages.json`); nothing is in Git or the IPA. Attribution is in
`LICENSES/Models/soniqo--Nemotron-3.5-ASR-Streaming-Multilingual-0.6B-ONNX-INT8/LICENSE`.

`IOSLocalLLM/Services/Voice/NemotronTranscriber.swift` is a Swift port of
NemotronMultilingualStt and StreamingMelSpectrogram from soniqo/speech-core
(<https://github.com/soniqo/speech-core> at `8294f9eaf5ed1acff8925c5baa72c32bb02622d2`), licensed under the
Apache License 2.0 (`LICENSES/Apache-2.0.txt`). It was changed to transcribe
whole clips and to use Accelerate's DFT.
## Model license evidence for public-distribution review

The 2026-10-01 source/revision inventory is in
`Docs/audits/appstore-model-license-inventory-2026-10-01.json`. Copies of the
nonempty upstream license and notice files fetched at those revisions are in
`LICENSES/Models/`; the release notice collector preserves them in the app.
The inventory includes declared upstream bases, not just converted artifacts.
License tags are author declarations and do not alone establish product-use
rights, territory eligibility, revenue thresholds, or required registrations.
No model weights were downloaded for this inventory.

**Built with Llama.** Optional Llama 3.1 and Llama 3.2 text models are governed
by their respective Meta Community Licenses and Acceptable Use Policies. The
in-app Attributions page displays the required credit prominently. The
`LICENSES/Models/meta-llama--*/NOTICE` files retain Meta's required attribution
notices alongside the agreements, and the release collector bundles them.

LFM 2.5 and LFM3 models use the **LFM Open License v1.0**, not Apache-2.0. Its commercial
grant has an annual-revenue condition applying to the publisher and related
entities. SD Turbo and SDXL Turbo use the **Stability AI Community License**;
its commercial grant also requires registration and revenue eligibility, or a
separate agreement. Packaging license texts does not substitute for meeting
those conditions.

The public build blocks FastVLM research-model use and Youtu while its territory
limitations remain unresolved. This does not establish approval for every other
model in the catalog. Stability AI Turbo model registration/enterprise eligibility,
Llama/Gemma/Liquid/NVIDIA terms, image-model inherited licenses, and model-specific
use restrictions remain release checks described in the App Store audit.

### Ternary Bonsai 2 9B (optional download)

- Publisher: PrismML; https://huggingface.co/prism-ml/Ternary-Bonsai-2-9B-mlx-2bit
- Audited revision: `f4e28a59531731c41b6dfac88cf271bd58f0a287`.
- License: [Apache-2.0](LICENSES/Models/Ternary-Bonsai-2-9B-LICENSE.txt);
  [publisher notice](LICENSES/Models/Ternary-Bonsai-2-9B-NOTICE.txt).
- Optional downloaded weights are not included in this source distribution.
- Token's text and vision adapters use the pinned PrismML MLX Hadamard primitives and
  the existing Qwen3.5 implementation; no publisher Python code is shipped.

### Ternary Bonsai 2.5 27B (optional download, GGUF)

- Publisher: PrismML; https://huggingface.co/prism-ml/Ternary-Bonsai-2.5-27B-GGUF
- Base model: Qwen/Qwen3.8-27B (Apache-2.0).
- Audited revision: `28a7093cc25bc151cc2b284c5570f12ce343fdcf`.
- License: [Apache-2.0](LICENSES/Models/Ternary-Bonsai-2.5-27B-LICENSE.txt);
  [publisher notice](LICENSES/Models/Ternary-Bonsai-2.5-27B-NOTICE.txt).
- Optional downloaded weights are not included in this source distribution. The
  downloader fetches only `Ternary-Bonsai-2.5-27B-PTQ1_0.gguf`; the PQ2_0, Q2_0,
  mmproj and publisher runtime files are not downloaded.
- The runtime decodes the PTQ1_0 tensor type with the tracked
  `Patches/llama.cpp-b13032-ptq1_0.patch` (and `Patches/llama.cpp-b11960-ptq1_0.patch`
  on the legacy b11960 tree); no publisher source is shipped.

### Qwen4-35B-A3B (optional download, GGUF)

- Quantization publisher: Unsloth; https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF
- Base model: Qwen/Qwen4-35B-A3B (Alibaba Qwen Team, Apache-2.0).
- Audited revisions: `85a51187d937d87d799be9a10fa30732ee31432c` (`UD-IQ1_S`)
  and `3260a77d6f04ad2a5b227b1915b6a1d148140fad` (`UD-Q4_K_XL`, Mac only).
- License: [Apache-2.0](LICENSES/Models/Qwen4-35B-A3B-LICENSE.txt).
- Optional downloaded weights are not included in this source distribution. The
  downloader fetches only the two `UD-IQ1_S` split shards
  (`UD-IQ1_S/Qwen4-35B-A3B-UD-IQ1_S-00001-of-00002.gguf` and
  `UD-IQ1_S/Qwen4-35B-A3B-UD-IQ1_S-00002-of-00002.gguf`), or on Mac the two
  `UD-Q4_K_XL` split shards, plus `LICENSE` and `README.md`.
- The runtime executes `qwen4exp` via upstream `llama.cpp` `b13145` (MIT,
  including vendored MIT-licensed `nlohmann/json` and `cpp-httplib` built from
  upstream `vendor/`) with the tracked patches
  `Patches/llama.cpp-b13032-ptq1_0.patch`,
  `Patches/llama.cpp-b13145-apple-moe-prefill.patch`,
  `Patches/llama.cpp-b13145-metal-event-timeout.patch`,
  `Patches/llama.cpp-b13145-tokai-spec-shim.patch`,
  `Patches/llama.cpp-b13145-les-inplace.patch` (LES in-place expert layout
  grafted from MIT-licensed `tc-mb/llama.cpp-omni` @ `76819dd`), and
  `Patches/llama.cpp-b13145-qwen4-perf.patch` (upstream PRs `#33695`, `#35642`,
  `#34973`, `#34961`, `#35118`, `#34822`, `#34164`, Apple UMA zero-blit direct
  I/O reader, and LES single-`pread` MoE cache integration;
  `scripts/build_qwen4_runtime.sh`); no publisher Python code is shipped.
- Qwen4-35B-A3B DFlash2 speculative drafter (optional download, GGUF):
  `maternion/Qwen4-35B-A3B-DFlash2-GGUF` (audited revision
  `7be07e1b0043b6de7365249638ff8444041f6c9c`,
  `Qwen4-35B-A3B-DFlash2-Q4_K_M.gguf` + `README.md`, Apache-2.0), quantized from
  `incoai/Qwen4-35B-A3B-DFlash2` / `RadixArk/Qwen4-35B-A3B-Dflash2` (Apache-2.0).
- NVFP4 Q8-trunk & LES streamed-experts variants (optional download): the
  project maintainer's GGUF conversion,
  https://huggingface.co/Hugme06/Qwen4-35B-A3B-NVFP4-GGUF, of
  RadixArk/Qwen4-35B-A3B-NVFP4 (NVIDIA Model Optimizer NVFP4, Apache-2.0).
  Audited revision `b50fdb3f2ae4f188b42e325f92dcd30e642206e6`; the downloader
  fetches either the six `Qwen4-35B-A3B-NVFP4-Q8T-*-of-00006.gguf` shards or
  the six `Qwen4-35B-A3B-NVFP4-Q8T-LES-*-of-00006.gguf` shards, plus
  `README.md` (this repository ships no separate `LICENSE` file; the base-model
  Apache-2.0 license above still governs the weights). Same base model and
  license as above.

### Pack of Pups (optional download, GGUF)

- Preset (`pack-of-pups-q2k-gguf`, high-memory iPhone/iPad & Mac): self-hosted
  re-conversion at
  https://huggingface.co/Hugme06/Pack-of-Pups-GGUF, audited revision
  `364d0f8aa8e71092dfddc8c2fe13369fb9beda31`. The downloader fetches the four
  split shards (`Pack-of-Pups-Q2_K-00001-of-00004.gguf` through
  `Pack-of-Pups-Q2_K-00004-of-00004.gguf`) and `LICENSE`.
- Upstream model: https://huggingface.co/LoyalAI/Pack-of-Pups (LoyalAI,
  Apache-2.0), a ternary fine-tune of Qwen/Qwen4-35B-A3B (Alibaba Qwen Team,
  [Apache-2.0](LICENSES/Models/Qwen4-35B-A3B-LICENSE.txt)). Started from
  https://huggingface.co/DogukanUrker/Pack-of-Pups-PTQ1_S-GGUF with routed
  experts un-rotated and stored as Q2_K while keeping the Q8_0 trunk and the
  4.5 GB ternary (`PTQ1_0`) n-gram table byte for byte.
- Runtime: executes `qwen4exp` + `GGML_TYPE_PTQ1_0` via the tracked
  `llama.cpp` `b13145` runtime (`scripts/build_qwen4_runtime.sh` with
  `Patches/llama.cpp-b13032-ptq1_0.patch`); no publisher Python code is shipped.

### MiniCPM5-15B-A2.5B (optional download, GGUF)

- Publisher: OpenBMB; https://huggingface.co/openbmb/MiniCPM5-15B-A2.5B-GGUF
- Base model: openbmb/MiniCPM5-15B-A2.5B (OpenBMB, Apache-2.0).
- Audited revision: `9f0e57b2c67d789c4d746ea10090653fa37886c9`.
- License: [Apache-2.0](LICENSES/Models/MiniCPM5-15B-A2.5B-LICENSE.txt).
- Optional downloaded weights are not included in this source distribution. The
  downloader fetches only `MiniCPM5-15B-A2.5B-Q4_K_M.gguf` and `README.md`; the
  BF16 and Q8_0 files in the same repository are not downloaded.
- The runtime executes `minicpm5_moe` via upstream `llama.cpp` `b13145`
  (`scripts/build_qwen4_runtime.sh`); no publisher Python code is shipped.
