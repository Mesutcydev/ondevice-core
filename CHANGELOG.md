# Changelog

This project follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/)
and intends to use semantic version tags for source releases.

## [Unreleased]

## [2.6.6] - 2026-12-27

### Added

- LFM3 1.7B with its DFlash2 drafter runs on Liquid AI's `lfm3-metal` engine on
  iPhones with an A19 or newer. The first load converts the model on the device
  (about 1.8 GB more storage, removed with the model). Other models and devices,
  and any failure of the engine, use llama.cpp as before.

### Changed

- Qwen4 35B: DFlash2 draft limits follow the expert cache's coverage, and the
  experts already in memory are preferred when routing.

## [2.6.5] - 2026-12-23

### Added

- Back up all chats, or one, to a JSON file with their pictures, and import it
  again (Chats > Manage chats). Cloud model choices, drafts and text only the
  model saw are left out.
- Control Center, Lock Screen and Action button controls: New chat and Voice
  conversation.
- Rename a chat from the chat list, the drawer and the chat's details. Chats are
  grouped by date.
- Function tools in `POST /v1/responses`.
- An MCP server that drops its connection is reconnected once by itself.
- Apple Declared Age Range integration (`<13`, `13–15`, `16–17`, `18+` gates),
  under-13 gate, automatic image-generation restriction for accounts under 16
  with system parental-control precedence, manual age-range check in Settings
  → Parental controls, and on-device Sensitive Content Analysis screening in
  Image Studio.
- **Scan Files folder** button in Models → On device: finds models copied into
  the app's Files folder (loose `.gguf` files, split GGUF shards,
  `.aimodel`/`.aimodelc` packs and model folders, including `Documents/Inbox`)
  and lists them as installed without duplicating multi-GB files.

### Changed

- Qwen4-35B-A3B on iPhone 18 Pro Max: switched default DFlash2 drafter to
  compact Q4_K_M (`draft_n_max = 7`), upgraded Apple UMA zero-blit MoE expert
  streaming to 16 threads with a 32 MiB host-side PLE cache and prefill MoE
  cache seeding (`seed_from_prefill`, eliminating cold-start decode stalls),
  added upstream llama.cpp Metal kernels, and tuned 12 GB MoE cache sizing
  (`2,048 MiB` cap with `640 MiB` DFlash2 reserve, `3/4` envelope).
- Faster first-answer latency (TTFT): emit token 0 before final-chunk DFlash2
  injection, run hybrid prewarm in a single sweep, preserve partial prewarm on
  cancel, and skip redundant mid-prefill checkpoints.

### Fixed

- Pack of Pups / Qwen4 hybrid MoE on 12 GB iPhones: fixed an out-of-memory
  jetsam crash caused by `kvGrowthBudget` doubling context from 8K to 16K
  alongside DFlash2 and added a live post-target headroom guard before
  attaching DFlash2.

- LFM3 and Qwen 4 keep the chat in memory after a tool call or Stop, so the next
  reply no longer re-reads it. LFM3 chats with thinking restore a saved state.
- DFlash2: tokens after the end of a reply are dropped, the repetition penalty
  counts each token once, and a memory warning can't free a drafter in use.
- A larger Qwen 4 expert cache is retried at half size before it is turned off.
- Photos sent in a chat, and images made in it, are kept when it is reopened.
- MCP: recovers from expired sessions and sign-ins, closes the old session when
  a server is edited (a new token no longer reaches the old address), and gives
  up on unreachable servers promptly.
- Local API: the model stops when a client disconnects, replies cut at the limit
  say so, and a restart can reuse the port.
- Returning to the app quickly no longer stops the reply or leaves the local API
  and Mac bridge off.
- Arabic: the page no longer covers the open menu.
- A new or another chat can be opened during a reply, after asking. Deleting the
  open chat from a list no longer brings it back.
- Lens, video and omni replies stop when the device gets critically hot.
- The local API screen, Mac connection states and app messages follow the
  chosen language.
- App-wide audit hardening: Mac bridge pairing accepts only private, loopback,
  link-local or `.local` hosts and blocks redirects; MCP sign-in rejects
  metadata/issuer URLs outside the server's own origin and blocks private
  addresses; web fetches stream with byte limits and log URLs without queries;
  "Include peer-to-peer (AWDL)" is now off by default.
- Age assurance fails closed in regulated regions, and the under-13 gate now
  also covers deep links, headless Siri/App Intents requests and Share
  Extension imports.
- Wipe All Data now also clears bridge pairing, Local API keys, temporary
  files, checklists, macros, recovery state and preferences; Keychain records
  are removed completely.
- Camera: fixed a capture-session race, recovers after interruptions, and
  keeps Lens orientation correct. Voice: fixed audio-engine restarts,
  transcription cancellation and playback watchdogs, and the orbs respect
  Reduce Motion and stop holding the GPU when idle.
- Chats save off the main thread, backup import is size-bounded, tool messages
  stay out of Markdown exports, and pictures stay attached when a chat is
  reopened.
- Knowledge base and attachments: chunking always progresses, lexical search
  is fair, imports are capped at 600k characters, and truncated attachments
  never split a UTF-8 character.
- Coding workspaces and GitHub: secret scanning catches unquoted secrets and
  more token prefixes, file staging is locked, and checkpoints, conflict
  resolution and previews are accurate.
- Settings: removed inactive controls, unified the Thinking toggle, fixed the
  Whisper speech-model picker fallback and the Voice Library filter reset.
- Download Live Activities: started/ended updates are serialized and orphaned
  activities are swept; the Downloads extension now supports iPad as well as
  iPhone.

## [2.6.4] - 2026-12-20

- Added the **Pack of Pups** catalog preset (`pack-of-pups-q2k-gguf`,
  `Hugme06/Pack-of-Pups-GGUF` @ `364d0f8a`, 18.6 GB in 4 shards + `LICENSE`,
  Apache-2.0): LoyalAI's ternary Qwen4-35B-A3B fine-tune with un-rotated Q2_K
  routed experts, Q8_0 non-expert trunk (~3.7 GB on Metal), and 4.5 GB ternary
  (`PTQ1_0`) lazy per-layer n-gram table on 12 GB+ iPhones and Apple Silicon
  Macs. Wired Qwen 4 family detection, chat template, 12 GB RAM download guard,
  Q8_0 hybrid Metal trunk estimate, audited revision pin, and notices.
- Updated `ChatTemplate.qwen4` (used by Qwen 4 and Pack of Pups) to emit the
  official leading `"Reasoning effort is set to high/off."` system turn so
  disabling Thinking actually suppresses reasoning, aligned GGUF system-prompt
  prewarm (`systemPromptPrefixParts`) and composer thinking toggles to re-warm
  for the active effort setting, fixed the `armPrewarm()` late-start cancel
  race, promoted prewarm to `.userInitiated` with miss/skip diagnostics, and
  added background `LlamaCppVLM.warmUpBackend()` Metal shader compilation at
  launch when an installed GGUF assistant is selected.
- Vision candidate ranking now uses explicit capability tiers (model family +
  parsed parameter count, byte proxy as tiebreak) instead of raw quantized
  memory size; added unit tests for tier parsing and ordering.
- Multimodal GGUF chat reuses the KV prefix of the previous image turn when the
  leading prompt chunks (including earlier image embeddings) are unchanged
  (`llama_memory_seq_rm` + per-chunk suffix eval), skipping repeated vision
  tower encodes; falls back to full prefill on any mismatch/failure and skips
  hybrid-checkpoint models.
- Staged-folder resolution for lossy basename candidates (`HFModels/<name>`,
  `LLMModels/<name>`, `FastVLMModels/<name>`) now verifies the folder's
  `.repoID` sidecar so cross-org folders cannot be picked by mistake.
- QA/NativeUI review host compiles again (added missing production sources and
  review-only catalog/toggle/settings stubs); drawer initial sync uses an
  explicit flag instead of the `oldValue == presented` check.
- Vision routing hardening: the on-demand GGUF `mmproj` projector is retried at
  image-send time when headroom opens up, detached with a graceful grounding
  fallback when live memory drops below its admission envelope, and cached
  across consecutive image turns only while headroom still covers the app
  reserve plus the projector footprint (released on text turns, failures, low
  memory, detach, or unload). Candidate discovery now also includes imported
  GGUF+`mmproj` / Hub-cached VLMs from the installed registry, snapshot
  candidates for 2 s to keep the send path off repeated directory walks, and
  the Metal residency probe only counts `ggml_metal_` errors.
- Native LES runtime: `create_packed_carrier` ignores repacking buffer-type
  overrides (CPU_REPACK et al.) instead of trusting them for carrier views;
  eager mmap prefetch is disabled only for expert-routed override patterns;
  `scripts/build_qwen4_runtime.sh --check` now verifies every stamped patch
  hash against `Patches/` so a changed patch cannot report a stale runtime as
  ready.
- Release provenance: `scripts/build_appstore.sh` refuses to archive from a
  dirty git work tree (override with `ONDEVICE_ALLOW_DIRTY_TREE=YES`) and
  stamps `source-commit.txt` into the release folder; backfilled artifact
  receipts for builds 144–146; corrected Qwen4 NVFP4 licence wording in
  `THIRD_PARTY_NOTICES.md` and the SBOM creation date.
- Downloader readiness counts optional README/LICENSE docs toward the recorded
  total when present (never gating readiness); model-brand assets gain a
  template/original intent validator (`scripts/verify_brand_assets.py`) and a
  consistent Anthropic vendor mapping; drawer initial state syncs via
  `onAppear` instead of an `oldValue == presented` trick.
- Replaced SmolVLM2-first vision routing with capability-first vision handling
  (`AssistantVisionPolicy`): vision-capable GGUF models (`MiniCPM-V 4.7`,
  `LFM3-VL`, `LFM3-Omni`, `Gemma 3`, and imported GGUF+`mmproj` pairs) now
  process chat images natively via on-demand `mtmd` projector loading with live
  memory gating instead of unloading or delegating to SmolVLM2.
- Dual-role MLX models (`Qwen3.5`, `Ternary Bonsai 2`, etc.) wait for Metal
  memory reclaim and promote directly to native shared vision when images are
  attached, falling back cleanly to bounded text chat if shared VLM load fails.
- Chat image grounding and Lens auto-fallbacks now prioritize the active vision
  model, an explicit Lens selection, or the strongest installed fitting VLM
  before falling back to SmolVLM2, and discovery now recognizes imported
  GGUF+`mmproj` bundles and Hub-cached VLMs.

## [2.6.3] - 2026-12-14

- Added vector model and provider brand logos (`@lobehub/icons-static-svg`, MIT)
  across the top model selector pill, Models cards, model details, Lens, Image
  Studio, onboarding, and API provider pickers, with a subtle loaded/working
  status dot badge on the leading icon and a clean downward chevron.
- Fixed installed Qwen4 NVFP4 / LES models disappearing from **Models → On device**
  after relaunch: removed the nonexistent `LICENSE` rule from `Qwen4Catalog`
  allowlists and made `HFModelDownloadManager.checkIfReady()` treat optional
  documentation/license files (`LICENSE`, `README.md`) as non-blocking for
  readiness while restoring on-disk byte counts.

## [2.6.2] - 2026-12-12

- Added the NVFP4 Q8-trunk Qwen4 35B tier to the Download Center — 43.9 GB,
  12 GB+ iPhone and Mac: RadixArk's NVFP4 W4A4 checkpoint with the non-expert
  trunk requantized to Q8_0 so the hybrid Metal + streamed-MoE residency fits
  the 12 GB iPhone budget, pinned to the published coordinated revision.
- Fixed three pre-existing iOS 27 Foundation path-form bugs that broke large
  multi-shard downloads: mixed `/var` vs `/private/var` path comparisons now
  use one canonical form in the download-scope check and the model-storage
  containment check, and the sandbox symlink-escape walk in the background
  download journal is actually enforced (it silently passed before).

## [2.6.1] - 2026-12-11

- Native iPad support: Token AI now ships as a universal app. The app launches
  upright on iPad in every orientation instead of the iPhone compatibility
  window that started rotated 90°, with the conversation sidebar pinned beside
  the workspace at regular widths and the same adaptive layouts for landscape,
  portrait, and Split View. iPhone presentation is unchanged (portrait only),
  and the share extension is presented on iPad the same as on iPhone.

## [2.6] - 2026-12-10

- Cards in answers: ask for a table, chart, diagram, checklist, timeline, or
  comparison — or start with `/diagram`, `/graph`, `/table`, `/chart`,
  `/flowchart`, `/mindmap`, `/timeline`, `/checklist`, `/compare`, or `/steps`
  — and replies render native SwiftUI cards matching Token AI's design system.
  Checklist ticks persist per message, interactive choices/options/forms return
  directly as your next message, and copy/share/speak/export stay lossless
  Markdown.
- Slash command popup: typing `/` in the composer shows every command with its
  purpose in a native popup above the composer; tap any command to insert it
  while keeping focus.
- Small-model friendly card grammar & output cleanup: card instructions adapt
  to 2–3B on-device models (with worked examples on slash turns), render-side
  repairs handle unfenced JSON, mislabeled `json` fences outside JSON Mode,
  repeated top-level array keys, phantom diagram endpoints, single-point bar
  charts, and leaked role boundaries outside fenced code blocks.
- Model-fit badge & warning colors: added Nanbeige, MiniCPM5/V, and Qwen-4
  family recognition so supported models no longer show false "tight fit"
  badges on high-RAM iPhones, distinguished "tight fit" vs. "may not load" on
  marginal pills, removed warning tints from GGUF format chips and active
  download indicators, and tuned light-mode warning orange (`#C2410C`, 5.18:1
  contrast on white) so warnings stay vivid orange instead of brown.

## [2.5] - 2026-12-06

- MiniCPM5-15B-A2.5B on-device support: added OpenBMB's 15B sparse MoE
  (`2.5B` active, official `Q4_K_M`, 9.12 GB, Apache-2.0) running on
  `llama.cpp b13032` (`minicpm5_moe`) with hybrid Metal + CPU MoE execution on
  8 GB+ / 12 GB+ iPhones (~1.2 GB Metal residency, 28 KB/token KV cache) and
  full Metal on 16 GB+ Apple Silicon Macs, official `minicpm5` chat template,
  live reasoning, and tool-use support.
- Qwen4 35B A3B on-device support: added Unsloth `Qwen4-35B-A3B-UD-IQ1_S` on
  12 GB+ iPhones and Apple Silicon Macs with hybrid Metal + CPU MoE execution
  (`use_extra_bufts = false`, `no_host` when CPU experts are active),
  SSD-streamed PLE embeddings (`LLAMA_LAZY_MODE_ON`), BOS/EOG-safe prompt
  window trimming, and official `qwen4` chat template defaults.
- Live reasoning & composer thinking toggle: wired the reasoning switch into
  the main chat composer, enabled thinking by default for Qwen4's publisher
  defaults, and auto-expanded `ODReasoningBlock` while live reasoning streams
  (collapsing neatly once the final answer begins).
- Folder & external-storage model imports: fixed canonical path validation for
  first-time imports under `/var` → `/private/var`, moved coordinated directory
  sizing/copying off `@MainActor`, added AppleDouble/Finder junk filtering
  (`.DS_Store`, `._*`, `__MACOSX`), iCloud placeholder detection, Diffusers
  `model_index.json` recognition, and immediate `InstalledModelRegistry`
  registration.
- Entitlements, background GPU lifecycle, typography & localization: stripped
  unprovisioned entitlements for clean App Store distribution, hardened
  `BGContinuedProcessingTask` + `MLXGenerationGate` lease lifecycle, fixed
  OpenMono weight mapping, bundled Qwen4/Bonsai/OpenMono notices, and completed
  14-language localization coverage.

## [2.3.3] - 2026-12-03

- In-app guidance & discoverability: added a live 3-step Getting Started
  checklist on Chats, dismissible first-visit tip cards across every workspace
  (Chat, Models, Lens, Voice, Image studio, Code, Classifiers, API server, and
  Device), one-tap contextual `?` help buttons that open directly to each
  workspace's User Guide chapter, searchable User Guide topics, sidebar list
  workspace descriptions and quick Guide shortcut, Chat starter prompts,
  plain-language inline hints (Installed vs. Loaded, task filters, Lens mode
  instructions, and composer toggles), and a unified "Reset guidance tips"
  control in Settings → Appearance.

## [2.3.2] - 2026-12-02

- Runtime & safety fixes: resolved MLX mid-generation memory-warning deadlock on
  `MLXGenerationGate`, GGUF prefix-cache exact-match stale-logit sampling,
  `LlamaCppVLM` cancel data race, `Edge0RuntimeBackend` Metal serialization and
  unload drain, `OmniVideoClip.monoPCM` buffer safety, LFM3-Omni unload drain,
  grown GGUF context init fallback, `MemoryPressureCoordinator` async cache
  reclamation, `WhisperRuntime` serialization + safety gates, and audio-session
  deactivation on early exit.
- Security, privacy & API fixes: fixed multi-file import path sanitization,
  OpenAI tool-call SSE streaming truncation (`sendFinal` → `send`), mid-stream
  API error reporting, SSRF redirect & IPv6/NAT64 validation, complete web
  history & diagnostics wipe, private `conversations.json` migration out of
  shared `Documents/`, and Mac bridge lifecycle/hardening.
- UI & iOS 27 updates: fixed Voice early-dismiss mic leak, voice-interruption
  gating on Continue/Regenerate/Quick Actions, leading keyboard-hide keys across
  all search/editor screens, Device storage parity, Lens/API visibility gating,
  44 pt hit targets, Reduce Motion consistency, iOS 27 `alert`/`confirmationDialog`
  item bindings, and `.swipeActionsContainer()` swipe-to-pin on Chats.
- Typography: adopted the open-source OpenMono typeface (Iosevka-based, SIL
  OFL 1.1) for the technical text layer — chat code blocks, tool-call detail,
  and the theme's mono style — while prose keeps SF Pro. Font files bundle
  under `IOSLocalLLM/Fonts`, the full license ships at
  `LICENSES/OpenMono-SIL-OFL-1.1.txt`, and OpenMono is credited in
  Settings → Legal → Open-source & Attributions plus `SBOM.spdx.json`.
- GGUF model selection & validation: added pure-Foundation GGUF header and
  filename classification (`GGUFFileClassifier`) so multi-file and hybrid
  Hugging Face repositories (such as `vaultpls/LFM3-1.7B-Looped`) select the
  standalone LLM GGUF while skipping speculative drafters (`DSpark`, `DFlash`,
  `EAGLE-3`, `LiliCorr`), `imatrix.gguf`, adapters, and redundant non-GGUF
  weights (`model.safetensors`), plus a `LlamaCppBridge` load-time guard for
  non-standalone architectures.

## [2.3.1] - 2026-11-29

- Imported GGUF models no longer share one fixed 4,096-token context. The
  window is sized at load from the model's own KV cost and the memory that is
  free: up to 16,384 tokens on 12 GB iPhones and 8,192 on others. LFM3 gets the
  full window; larger models keep 4,096 or 8,192.
- "Full" response length now means half the active window instead of a flat
  4,096 tokens, so a long page can reach 8,192 tokens on a 12 GB iPhone.
- A Continue button appears under a reply that stopped at its token limit and
  resumes it in the same message.
- The repetition penalty now reaches GGUF chats; it had been disabled by an
  invalid window value.
- Settings shows the response length that is actually set, and a length picked
  in the composer sheet survives a relaunch.

## [2.3] - 2026-11-26

- Added the optional Ternary Bonsai 2.5 27B PTQ1_0 text model for on-device
  chat, reasoning and coding on supported devices with at least 12 GB RAM.
- Increased Bonsai 2.5's bounded context to 8,192 tokens and its default reply
  budget to 4,096 tokens, with additional memory admission headroom and existing
  thermal safeguards. Saved per-model settings still take precedence.

## [2.1.7] - 2026-11-10 (TestFlight, not yet on the App Store)

- The Local API Server answers every request on a reused connection; the
  second request used to wait 30 seconds and then fail.
- "Wipe all on-device data" also stops downloads in progress, so a wiped
  model no longer comes back.
- Leaving the app while a web lookup, document search or image is being
  prepared returns the prompt to the input box instead of starting the model
  in the background, and background cleanup always ends its background task.
- Web pages larger than 2 MB are refused while loading, not after.
- Lens captions on LFM3 vision models no longer carry the previous caption's
  repetition penalty.
- A tool call is recognised when the text before it has an unpaired quote.
- Voice history drops a turn that never got a reply, Lens Live stops when
  Stop is tapped while the model is busy, and a chat keeps its newest five
  unsent drafts.
- The voice screen no longer closes by itself after an audio interruption;
  after a call or Siri, tap Resume.
- A neural voice that is not downloaded or fails to load falls back to
  Apple Voice with a notice instead of blocking voice mode or going silent.
- If speech stalls after a reply, the microphone returns within 15 seconds,
  and it waits for the reply to finish playing.
- JSON mode in Settings no longer affects voice replies.
- The Voice engines screen shows one card per engine, with size, an "in
  use" check, a confirmation before downloading and a progress bar.
- Large downloads no longer risk the app being closed when they finish.
- Storage Cleanup no longer removes an image model that is still
  downloading, starts with every model and partial download kept (clearing
  partial downloads restarts paused ones), reports freed space from measured
  sizes, lists image, Core AI and classifier models, and says so when a model
  could not be removed instead of reporting success.
- Image-model downloads can be cancelled from Models, Downloads and Image
  studio.
- Deleting the loaded GGUF Lens model now unloads it, so its memory and disk
  space are released.
- The Models page no longer re-reads download receipts from disk for every
  streamed token or download progress tick.
- A download that failed because the repository needs a Hugging Face token
  opens the token sheet from its Resume button, then retries.
- Model search keeps "Search Hugging Face" visible while typing and passes
  the query on; an empty "On device" search offers the catalog.
- Importing a model shows the Import button as busy until the copy ends.
- Hub downloads show the amount transferred and an estimate of time left.
- French, Portuguese, Italian, Greek, Romanian, Russian, Simplified Chinese
  and Korean are translated across the main interface, model management,
  settings, chat, the coding workspace and the permission prompts.
  Developer diagnostics, the voice validation tools, parts of the GitHub
  workspace and the text of toasts are still English. Mistranslated Greek
  and Romanian buttons are corrected.
- Titles, rows and captions built from the app's shared components now take
  their text from the translation catalog.
- The drawer's destination grid switches to two columns when a language's
  labels would not fit three, so names such as "Студия изображений" are no
  longer cut off.
- Cancelling an image-model download while that model is generating now
  explains why nothing happened, and a gated-model retry only follows a newly
  saved token.
- The "Manage model storage" subtitle is translated, and model summaries are
  no longer cut short at the largest text sizes.
- Removed the unused legacy model manager and repository repair sheet.

## [2.1.6] - 2026-11-08

- Fixed a freeze on iOS 27 that could close the app in the middle of a
  voice conversation.
- Spoken replies no longer go silent when Apple's voice stalls or audio
  switches to AirPods: voice mode recovers and the microphone turns back on.
- Voice chat answers directly and briefly, without hidden reasoning.
- Leaving the app pauses voice mode; "Try again" continues the same
  conversation. A failed voice reply now says why.
- When a downloaded voice does not fit in memory beside the chat model, the
  Apple voice speaks instead.
- Fixed voice chat failing with "Error reading 'config.json'" when the chat
  model was a GGUF imported from Files.

## [2.1.5] - 2026-11-04

- Lens Live: LFM3 Omni watches the camera and writes a short comment every
  few seconds, newest first, until stopped.
- Lens results and Live comments can be read aloud with "speak in lens" in
  Voice settings.
- The Voices page shows installed voices again.
- Supertonic 3 joins the voice catalog: one downloadable neural voice model
  (~400 MB) that speaks 31 languages, every interface language among them,
  with ten voices. Replies are read in their own language.
- Paradee-8M is a 9 MB English neural voice (two voices) that reads far
  faster than real time.
- Apple's on-device SpeechAnalyzer is a new hold-to-talk speech-to-text
  choice that needs no download.
- Parakeet TDT 0.6B v3 (~670 MB) is a downloadable speech-to-text choice
  for 25 European languages, detected automatically.
- Nemotron 3.5 ASR (~755 MB) is a downloadable speech-to-text choice that
  covers every interface language, Turkish, Hindi, Arabic and Japanese
  included. ONNX Runtime moves from 1.23.0 to 1.30.0 to run it.
- An optional whisper.cpp v1.9.5 runtime can be built beside 1.8.4 and
  selected with ONDEVICE_WHISPER_ROOT.
- Whisper tiny, small and large-v3-turbo can be downloaded alongside base;
  dictation uses the most accurate one installed.
- KittenTTS and Kokoro say "er" sounds again: "her bird heard" used to come
  out as "her bed head" because the phonemizers spelled the vowel in a way
  neither model was trained on.
- Research builds download the same audited Kokoro revision as the App
  Store build, and the catalog shows its real size (~330 MB).

## [2.1.4] - 2026-10-31

- The assistant starts an image only when the user asked for one, so a
  request for code or text right after an image gets an answer.
- Opening Voice settings or choosing the System voice no longer freezes the
  app on iOS 27.2: Apple's voice list now loads off the main thread.

## [2.1.1] - 2026-10-28

- Added optional Liquid AI LFM3 1.7B (text) and LFM3 VL 2B (images)
  downloads, plus Ternary Bonsai 2 9B, and moved GGUF chat, Lens and
  classifier execution onto a newer llama.cpp runtime.
- Assistant image questions now carry up to 1,600 pixels of detail into
  inference and give the answering text model both the vision model's
  description and the phone's OCR, with explicit uncertainty guidance
  instead of guessed text or numbers.
- An installed visual model the user selected is tried before the compact
  SmolVLM2 fallback. If it cannot load on this device, other installed visual
  models are tried lightest first; when none can run, the composer offers the
  smallest download instead of only reporting an error.
- Sent image previews have a fixed size and cached rendering, and streaming
  replies no longer combine competing scroll-position updates, so the image
  and thread stay still while tokens arrive.
- Wide windows pin the sidebar; the conversation can also open its details
  from the chat menu.

## [2.0.1] - 2026-10-26

- Assistant answers about attached images with every model type: vision
  models read the pixels, other runtimes get an on-device visual description,
  with a one-tap visual model download when none is installed.
- Sends after returning to the app load the chat's own model instead of the
  saved default, which failed with "The model changed while this request was
  waiting". Image grounding and voice mode use the same model.
- Opening a past chat selects its model without loading weights.
- Search chats matches text in every turn.
- The conversation store never replaces a file it couldn't read, decodes
  records individually, and can't be rewritten by a save racing a wipe.
- Wipe also removes classifier models, saved classifier tasks and generated
  images. Auto titles use a bounded prompt and never overwrite a rename.
- Removed the unreachable iCloud sync code, its CloudKit entitlement and every
  claim about it in the listing, privacy policy (v8) and user guide.

## [2.0] - 2026-10-24

- Rebrand the working OnDeviceMax app as Token: Local AI Studio, retaining its icon and app behavior.
- Use the Token AI bundle ID, shared app group, extension IDs, URL scheme, privacy and support links.

## [Unreleased]

### Added

- Optional GitHub repository tools, off by default, with device sign-in,
  device-only Keychain credentials, per-chat repo/branch selection, staged edits,
  native publication review, atomic commits, branches, pull requests and forward reverts.

### Changed

- Kept the chat model picker at the top for both local and API models, shortened
  its pill to the model name, and matched API provider rows to the local model list.
- Removed assistant sparkle badges and restored the ruled reasoning timer and
  animated reply bar through waiting, reasoning, and answer streaming.

### Build history

- **47 (2026-09-21):** Switched FastVLM's default to a reachable repository,
  repaired stale download settings and retry behavior, added a destination
  writability check, and kept model download actions on one line. Reduced the
  oversized API server and storage cleanup buttons. See
  `Docs/DESIGN_FIX_2026-09-20.md` (Round 2).
- **48 (2026-09-21):** Made Discover card Download actions start a transfer,
  gave Installed and Discover model rows card layouts, and aligned Lens model
  readiness with the vision model picker's full installation check. See the
  same document (Round 3).
- **49 (2026-09-21):** Added repair and clearer errors for unwritable model
  folders, looked for FastVLM's downloaded Core ML encoder inside its model
  directory, corrected accent-button contrast, and cleared overlapping or
  duplicate chat controls. See the same document (Round 4).
- **50 (2026-09-22):** Centered the boot splash across the full screen,
  matched its light background to the system launch screen, and added a
  minimum display time. See the same document (Round 5).
- **51 (2026-09-22):** Refined the chat empty state and consolidated the voice
  session accessory and workspace action into one bottom bar. These changes
  are inferred from source modification times before the build 51 archive;
  no separate release note was recorded.
- **52 (2026-09-22):** Refined composer and keyboard placement with measured
  clearance below the composer and a leading keyboard-dismiss key. These
  changes are inferred from source modification times before the build 52
  archive; no separate release note was recorded.
- **83 (2026-10-09):** Added the opt-in TurboQuant cache update, retaining the
  PrismML Bonsai 1-bit runtime and existing memory/refusal paths. Corrected
  metadata-cache actor declarations and classifier metadata diagnostics.
  Release archives now require the reviewed dependency lockfiles and support
  explicit owner API signing authentication. Fresh 1.0 (83) export is verified
  and available to internal TestFlight testers. Physical-device unit execution
  remains blocked by signature trust; public App Review conditions remain open.
  See `Docs/APP_STORE_RELEASE_AUDIT_2026-10-09.md`.

Builds 47–49 received device reports that drove the next round of fixes. The
full release hardware gate, including real inference, camera and microphone
checks, remains open. Builds 51–52 have no recorded device verification.
Build 52's source-only IPA omits the bundled VLM and FastVLM Core ML package;
Lens may download approximately 520 MB on first use, and the FastVLM path is
unavailable without its encoder package.

### Security

- Local API / Mac bridge: an oversized `Content-Length` no longer overflows the
  HTTP parser. Any LAN host could previously crash the app with one
  unauthenticated request while the API server was on. See
  `Docs/RELEASE_AUDIT_BUILD52_2026-09-23.md`.
- Local API and Mac pairing failures are throttled per remote host, so one
  failing peer cannot lock out all clients. The Local API now permits at most
  8 simultaneous connections per host and 32 overall.

### Fixed

- Image studio → Share → Save Image no longer terminates the app (added
  `NSPhotoLibraryAddUsageDescription`).
- The status bar follows the appearance instead of forcing dark text, which was
  invisible in dark mode.
- A paired Mac bridge can advertise over Bonjour again (`NSBonjourServices`).
- Updated audio taps, playback, session interruption handling and share
  extension item loading for the iOS 27 APIs. Corrected misleading weak
  captures in service callbacks.
- Removed 16 unreferenced view files from the app target, with restorable
  copies under the ignored `build/removed-dead-views-2026-09-23/` directory.

### Changed

- **API server page** rebuilt after the OnDevice LAS operator homepage, in this
  app's native language: live runtime activity with tokens per second, device
  health, per-protocol connection URLs, confirmed key rotation, Share
  connection, inline quick start, the served-endpoint catalog, model Unload,
  and the previously hidden Nearby devices (AWDL) setting. A revealed API key
  hides when the app leaves the foreground.

### Added

- One-page first-run onboarding (`Views/OnboardingOnePager.swift`), shown
  after the legal gate: a README-style capability table (MLX, GGUF, Core AI,
  Core ML, Stable Diffusion plus the product surface), a plain-language
  privacy note, and a single primary action. Replaces the retired multi-page
  tour; compiles into the DesignReview harness verbatim.
- `Docs/UI_CONSISTENCY_AUDIT_2026-09-19.md`: the state of every layout conflict,
  control-proportion and dead-affordance finding from the app-wide audit, what
  was fixed and what is deliberately left.
- **API server workspace** in the leading sidebar: the local HTTP server is a
  retained primary workspace rather than the former Mac pairing sheet. Mac
  pairing is hidden (its implementation and stored credentials are preserved),
  and legacy bridge navigation requests redirect to the API workspace.
  Enable/stop, port validation, key rotation and model selection remain wired
  to the existing services. See `Docs/API_SERVER_WORKSPACE_2026-09-20.md`.
  Ships in sideload build 44 (`OnDeviceMax-sideload-entitled-1.0.0-44.ipa`).

### Changed

- App-wide design unification to the Studio language: Home rebuilt (Lens /
  Voice / Mac tiles and the hero mic action removed; editorial rows and
  hairlines), Models tab chrome restyled (mono eyebrows, neutral storage bar,
  flat search field, ink-underline role picker, square-cut chips and badges),
  Mac bridge hero and Voice library flattened off gradient styling, and 108
  legacy capsule controls swept to the 9 pt square-cut grammar. Vendor
  gradient monogram tiles render neutral with ink glyphs.

- **Navigation shell**: the bottom navigator is gone. The shell is a
  conversation home page (pinned/recent list, native search, Voice and New
  chat) with every feature in a leading sidebar — Library, Current chat, Lens,
  Voice, Image studio, Models, Device, API server, search and history, with
  Chat and Settings anchored at the foot. Visited workspaces stay mounted so
  chat drafts, attachments and scroll state survive navigation. See
  `Docs/SIDEBAR_NAVIGATION_2026-09-19.md`. This supersedes the earlier
  `TabView` direction and is also the structural fix for the composer/tab-bar
  conflict: two bottom `safeAreaInset`s used to stack, putting the bar between
  the field and the keys.
- **Round 2 refinement**: camera and voice ownership serialized (late
  callbacks rejected by operation IDs, background transitions preserve
  explicit demand), one persistent voice accessory across all workspaces,
  Lens capture-then-review flow with per-operation pixel/prompt capture,
  conflict confirmation when chat/model/image work would take the runtime
  from an active voice session, chat list snippets, and compact voices /
  image / models / device surfaces. See `Docs/ROUND2_IMPLEMENTATION.md`.
  Ships in sideload build 45 (`OnDeviceMax-sideload-entitled-1.0.0-45.ipa`).
- **Design polish pass**: the Downloads sheet leaves the retired lowercase-mono
  dialect — sentence-case labels, sans card copy, and a blue accent capsule
  for Download/Retry replacing the inverted white slab. Image studio gains a
  designed empty state (a placeholder canvas in the result slot) and its
  prompt suggestions are one grouped card. API server and model statuses are
  color-coded. See `Docs/UI_DESIGN_AUDIT_2026-09-20.md`. Ships in sideload
  build 46 (`OnDeviceMax-sideload-entitled-1.0.0-46.ipa`).
- **September 20 native UI pass**: chat composer (one continuous surface,
  measured multiline input, model pill, Voice/Send/Stop), explicit Dictate
  text destination, reply actions with disclosed model/timing details,
  conversation drawer with create/manage groups, compact voice library and
  session, image studio with real result canvas, native Installed/Discover
  models control, and a scrollable Device surface — all rebuilt on native
  controls, system typography and the 4/8/12/16/24/32-point spacing scale.
  Legacy route requests redirect; the old generator sheets were removed. See
  `Docs/UI_UX_BRIEF_2026-09-20.md`. Ships in sideload build 43
  (`OnDeviceMax-sideload-entitled-1.0.0-43.ipa`).
- **Chat composer** rebuilt as one contained panel — Liquid Glass on iOS 26 (the
  same material as the tab bar), a single accent run key, icon-only `Attach` and
  `Reason` controls, and the runtime status in its own strip above it. The field
  and controls share one row, so an empty composer is a bar rather than an
  expanded text area, and a long prompt grows to five lines before scrolling.
- **Keyboard**: one hide key, on the leading edge of the keyboard's own
  accessory row, so nothing competes with the composer's send button.
- **Typography**: `KoduTheme.sans`/`display`/`mono` no longer address SF faces by
  name. `Font.custom(".SFUI-Regular", …)` cannot be resolved by CoreText, so
  every label in the app had been rendering CoreText's last-resort face, Times
  New Roman. The app is SF Pro again, and Dynamic Type still scales.
- **Models screen** now reaches real destinations: discovery, Core AI packs,
  storage cleanup, and per-model details / configure / export / delete. Each of
  those previously did nothing but switch to the Models tab it was already on.
- **Proportions**: 16 controls that drew below 44pt (down to a bare 13pt glyph)
  now carry full tap targets, and four corner radii moved onto the radius
  ladders. `StudioSpacing.tabBarClearance` is 24, not 140 — a native `TabView`
  already reserves the bar.

### Fixed

- Deleting a model now deletes it (the confirmation dialog was inert); export
  writes a file; configure opens the per-model settings sheet.
- The conversation picker no longer presents a share sheet from inside itself.
- Duplicate affordances removed: history as both a toolbar glyph and a menu
  item, `Details` both on the row and in its menu, and two "choose a model"
  buttons on an empty thread.
- Capturing is no longer possible with no vision model selected — the shutter is
  disabled instead of failing later from the inference path.
- Removed the dead old Lens tab stack from `ContentView` (`CameraRootView` and
  eight helpers, nothing instantiated any of them): 2434 → 748 lines.
- FastVLM's verified-unreachable text-model trap now logs a diagnostics fault
  before trapping, so CrashReporter's post-crash trail records the state that
  led there instead of a bare, context-free SIGABRT.
- The Settings Whisper STT block now fails with a descriptive precondition
  message if the `whisper-base-en` catalog entry ever goes missing, instead of
  force-unwrapping an arbitrary first catalog model.
- Removed LensFramePreparer's duplicated `modelMinimumSide` switch (and its
  stale TODO); the tile-fit path already reads the single source of truth,
  `VLMCapabilities.minimumProcessorSide`.

## [1.0.1] - 2026-10-10

### Added

- Thirteen public API provider presets and custom endpoints, with Keychain
  credentials, explicit catalog refresh, manual model IDs, and API privacy consent.
- Chat tool-result pills, context-compaction notices, timed reasoning animation,
  and a red Stop button, retaining the existing scrolling and streaming caret.

### Changed

- API provider/model selection stays in the composer; local model selection
  stays in the centered top bar. Switching preserves the conversation and draft.
- Provider configuration and model selection use the app's shared Settings cards,
  semantic typography, appearance, and native monochrome controls.
- App and share-extension release metadata now use **1.0.1 (1)**.

## [1.0] - App Store candidate

- Set the app and share extension to version 1.0, build 1, for the fresh
  OnDevice Max App Store Connect record. Public App Store submission remains
  subject to the open compliance and hardware checks in
  `Docs/APP_STORE_COMPLIANCE_AUDIT_2026-10-01.md`.

## [1.0.0] - 2026-09-17

### Changed

- Forked OnDevice Core as **OnDevice Max**: the app, share extension, unit-test
  and UI-test bundle identifiers, App Group, CloudKit container, URL scheme and
  every internal identifier namespace now use `com.mesutcydev.ondevicemax`. The
  two products install side by side and share no container, keychain service or
  Spotlight domain.
- Aligned the open-source release metadata (CITATION.cff, SBOM) to the 1.0.0
  marketing version already declared by `project.yml`.

### Fixed

- `scripts/validate_open_source.sh` compared the two committed SwiftPM lockfiles
  through the retired `IOSLocalLLM.xcodeproj` / `IOSLocalLLM.xcworkspace` paths,
  so the hygiene check failed on a missing file before it ever reached the
  version, secret and action-pinning checks. It now reads the generated
  `OnDeviceMax.*` paths.
- Sideload build 110 restores the OnDevice LLM display name and preserves the
  share extension's application-group entitlement during ad-hoc packaging.
- Imported GGUF assistants now receive their chat template, sampler
  settings, and system/tool prompts. Recurrent Gemma 3n / Gemma 4 E-series
  keep the compact 512/128 workaround; dense Gemma 4 12B/31B do not.
- MLX seed, frequency penalty, and presence penalty settings are applied.
- Local API chat/responses/messages replies report real token usage.
- Truncated replies are labeled in the chat chrome; the compact GGUF
  128-token cap is visible on the token-cap chip.
- Release-styled app builds no longer embed the unit-test bundle.
- Chat prompts no longer invite invented tool results, citations, or live
  data. Gemma templates fold the system prompt into the first user turn
  once instead of duplicating it.
- Standard GGUF assistants no longer inherit the smaller MLX-family output
  cap; Ornith continuation resumes at the correct KV-cache position.
- Speculative model prefetch now runs only after model load while charging and
  thermally nominal, reducing idle disk work and phone heat.

### Added

- In-chat streaming, approval, running-tool, citation, and image-generation
  cards. Web/file tool consent stays in the transcript.
- True Continue: tap Continue or the cut-off chip to resume the same
  assistant turn. Standard GGUFs reuse the live KV when it is still
  resident; otherwise the open assistant turn is re-prefills. No fake
  "please continue" user message.
- Standard imported GGUFs reuse matching prompt-prefix KV across turns
  instead of clearing the cache every send. Compact Gemma 3n / E-series
  still recreate context.

## [3.2.6] - 2026-07-29

### Added

- OpenSSF Scorecard analysis with public results and code-scanning upload.
- Reproducible source-release archives with SHA-256 checksums and
  GitHub/Sigstore provenance attestations.
- Release verification instructions for contributors and downstream users.

## [3.2.5] - 2026-07-29

### Added

- Open-source governance, provenance, validation, security-model, citation,
  SBOM, and coding-agent documentation.
- Reproducible root-level llama.cpp and whisper.cpp framework build tooling.
- Standalone licensing and notices for VoiceAgentOrb.

### Changed

- Repository identity standardized as `ios-local-llm`.
- Dependency lockfiles synchronized.
- Qwen3 license metadata corrected to Apache-2.0.
- Privacy and network disclosures aligned across repository and in-app text.

### Security

- Added high-confidence Clang warnings and static analyzer checks.
- Expanded responsible disclosure and repository validation guidance.

[Unreleased]: https://github.com/Mesutcydev/ios-local-llm/compare/v3.2.6...HEAD
[3.2.6]: https://github.com/Mesutcydev/ios-local-llm/releases/tag/v3.2.6
[3.2.5]: https://github.com/Mesutcydev/ios-local-llm/releases/tag/v3.2.5
