# Source provenance

This record separates original work from imported or adapted material. It is
not a substitute for the license texts.

## Maintainer attestation

As of 2026-12-28, the maintainer represents that the original project code and
documentation were created for this project or contributed under the MIT
license, except where a file, notice, history entry, or the table below states
otherwise. The source tree includes separately licensed third-party source code,
engines, fonts, and assets—notably `Liquid4All/lfm3-metal` (LFM Open License
v1.0, commercial revenue threshold applies), `coreai-models` (BSD-3-Clause),
`FastVLM.swift` (Apple Sample Code License), `OpenMono` (SIL OFL 1.1),
`NemotronTranscriber.swift` (Apache-2.0), and `cmudict.txt` (CMUdict license).
No App Store signing keys, provisioning profiles, user data, model weights,
generated native frameworks, or private service credentials are part of the
source distribution.

## Known imported or adapted material

| Material | Repository location | Origin | Terms |
| --- | --- | --- | --- |
| lfm3-metal engine (modified) & draft vocab | `IOSLocalLLM/Services/LiquidMetal/lfm*`, `vision.h`, `IOSLocalLLM/Resources/LFM3DraftVocab.bin` | Liquid AI (`Liquid4All/lfm3-metal`) | LFM Open License v1.0 (\$10M annual-revenue commercial cap; not MIT) |
| Apple Core AI model runtime | `Packages/coreai-models/` | `apple/coreai-models` | BSD-3-Clause; notice retained |
| FastVLM sample implementation | `IOSLocalLLM/Services/FastVLM.swift` | Apple ml-fastvlm | Apple Sample Code License |
| MLX Stable Diffusion implementation | `IOSLocalLLM/Vendor/StableDiffusion/` | ml-explore (MLX Stable Diffusion) | MIT (Copyright 2024 ml-explore); local license retained |
| OpenMono typeface | `IOSLocalLLM/Fonts/` | `anomalyco/openmono` | SIL OFL 1.1; license retained |
| LobeHub model & provider SVG icons | `Packages/OnDeviceUI/Sources/OnDeviceUI/Resources/DesignAssets.xcassets/ModelBrands/` | LobeHub (`@lobehub/icons-static-svg`) | MIT; trademarks belong to respective owners |
| LocalMCPKit | `Packages/LocalMCPKit/` | vzrmcp Contributors | MIT; local license retained |
| Supertonic Swift pipeline adaptation | `IOSLocalLLM/Services/Voice/SupertonicPipeline.swift` | `supertone-inc/supertonic` | MIT; notice retained |
| onnx-asr TDT decoding adaptation | `IOSLocalLLM/Services/Voice/ParakeetTranscriber.swift` | `istupakov/onnx-asr` | MIT; notice retained |
| Nemotron ASR Swift port | `IOSLocalLLM/Services/Voice/NemotronTranscriber.swift` | `soniqo/speech-core` | Apache-2.0; notice retained |
| llama.cpp b13145 LES & Qwen4 patches | `Patches/llama.cpp-b13145-les-inplace.patch`, `Patches/llama.cpp-b13145-qwen4-perf.patch` | Grafted `tc-mb/llama.cpp-omni` & upstream `ggml-org/llama.cpp` PRs | MIT |
| CMU Pronouncing Dictionary | `IOSLocalLLM/Resources/Voice/cmudict.txt` | CMUdict | CMUdict license retained |
| Voice orb inspiration/adaptations | `Packages/VoiceAgentOrb/` | thinking-orbs | MIT; notice retained |
| llama.cpp | `ThirdParty/llama.cpp` submodule | ggml-org | MIT |
| whisper.cpp | `ThirdParty/whisper.cpp` submodule | ggerganov | MIT |

Model weights and generated artifacts are intentionally excluded. Their terms
must be reviewed at their source before download or redistribution.

See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md), [REUSE.toml](REUSE.toml),
and the retained license files for machine- and human-readable detail.
