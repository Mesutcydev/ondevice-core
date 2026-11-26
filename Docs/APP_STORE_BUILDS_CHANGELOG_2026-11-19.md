# App Store / TestFlight builds changelog — Token: Local AI Studio (OnDevice Max)

App `6774354746`, bundle `com.token.TokenAI`. Compiled 2026-11-19 from the
per-build release records in `Docs/Releases/` (branch `ui-audit-fixes`) and
`AppStoreMetadata/`. Builds without a `Docs/Releases` record are noted from the
version-localization and CHANGELOG history.

## Before the recorded window (no per-build notes kept)

- **1.0.0 (10) — 2026-09-17/18** — first OnDevice Max sideload build: fork identity, Studio design language, sidebar navigation.
- **1.0 (1) / builds ~44-55 (Sep 20-23)** — API-server workspace, sidebar navigation, dead-view cleanup, security fixes (Content-Length overflow, throttling).
- **1.0 (83) — 2026-10-09** — first TestFlight beta: opt-in TurboQuant, signing/actor fixes. Apple `VALID`, `IN_BETA_TESTING`. Release audit: `Docs/APP_STORE_RELEASE_AUDIT_2026-10-09.md`.
- **1.0.1 (4) — 2026-10-11** — 13 API provider presets with Keychain, tool-result pills, reasoning animation, Stop button.
- **2.0 (10) — 2026-10-24** — rebrand to Token: Local AI Studio (Token AI bundle ID, app group, links).
- **2.0.1 (10) — 2026-10-26** — image Q&A with every model type, per-chat model reload fix, chat search, iCloud sync removed.
- **2.1.1 (80) — 2026-10-28** — LFM3 1.7B / LFM3 VL 2B / Bonsai 2 9B downloads, newer llama.cpp runtime, image-detail inference.
- Builds 81–83 and 112–115 have no release records (112–115 follow the rejected 2.1.6 upload and the Nov 18 pytest CVE bump to 115).

## Recorded builds (TestFlight notes, per build)

## 2.0 (71) — 2026-10-28  [testflight-notes-en-US.txt]
• Added iPhone Duo support.
• Token AI 2.0 brings chats, Lens, voice, models and Image Studio together in a new workspace.
• Find saved conversations with search and pins, and manage compatible model downloads, imports and storage.
• Choose voices for spoken conversations and work with photos or camera captures using supported vision models.
• Create images with supported local models, with optional PIN-protected parental controls.
• Connect compatible tools through the authenticated Local API Server on a trusted local network.
• Optional iCloud conversation sync and separately controlled web tools.

Please test model downloads, chat, Lens, voice, sharing, Live Activities and the local API. Physical inference, iCloud sync and upgrade retention need beta testing.

## 2.0 (72) — 2026-10-28  [testflight-notes-en-US.txt]
• Added iPhone Duo support.
• Token AI 2.0 brings chats, Lens, voice, models and Image Studio together in a new workspace.
• Find saved conversations with search and pins, and manage compatible model downloads, imports and storage.
• Choose voices for spoken conversations and work with photos or camera captures using supported vision models.
• Create images with supported local models, with optional PIN-protected parental controls.
• Connect compatible tools through the authenticated Local API Server on a trusted local network.
• Optional iCloud conversation sync and separately controlled web tools.

Please test model downloads, chat, Lens, voice, sharing, Live Activities and the local API. Physical inference, iCloud sync and upgrade retention need beta testing.

## 2.1.2 (84) — 2026-10-28  [testflight-notes-en-US.txt]
• Preview HTML replies inline: tap Preview on an HTML code block to run it in a sandboxed viewer that blocks network access. Switch between Preview and Source, reload, or stop it at any time.
• Image models now split into On device and Discover in the image model picker, so models that are available to download are no longer hidden behind the installed list.
• Downloads now lists every transfer in one place — language models, Core AI packs, classifiers and image models — with progress and the pause, resume, cancel or retry actions each model supports.
• Model library: choosing the Image filter opens the catalog when no image model is installed yet, and the capability row now shows when more filters are off screen.
• Failed model downloads keep their error message visible so the failure is readable before you retry.

Please test image model discovery and downloads, the combined Downloads screen, and HTML previews from assistant replies.

## 2.1.2 (85) — 2026-10-29  [testflight-notes-en-US.txt]
• LFM3 1.7B can now write a short answer before it calls a tool. The tool still runs, and that text stays in the chat.
• With a GitHub repository selected, LFM3 keeps its instructions and tools. Previously the start of its prompt could be cut off, so it could miss tools or rules.
• File changes LFM3 stages in a repository keep their exact indentation and final newline.
• LFM3 now uses Liquid AI's recommended sampling (temperature 0.1) unless you saved custom settings for it. Model settings shows these as "Model card defaults".
• Long conversations with downloaded GGUF models keep the assistant's instructions when the chat outgrows the model's context window; older messages are summarized instead of cut off.

Please test LFM3 1.7B with tools (calculator, web search and a GitHub repository), staging a file edit, and a long conversation with any GGUF model.

## 2.1.2 (86) — 2026-10-29  [testflight-notes-en-US.txt]
• Code tab: Choose repository now opens GitHub settings, your repositories' branches and Enter a repository. These buttons did nothing before.
• The repository page has a new design. When GitHub is off or not connected, it says what to do and offers one Open GitHub settings button. When connected, it shows your GitHub account (which also opens GitHub settings), the current repository with its actions, and your repositories as a clean list.
• The Branch and Add repository pages match the new style.
• Also includes the LFM3 improvements from build 85.

Please test the Code tab with GitHub tools off, signed out and signed in: open Choose repository, go to GitHub settings and back, then pick a repository and branch.

## 2.1.3 (87) — 2026-10-31  [testflight-notes-en-US.txt]
• Documents: when you ask LFM3 (or another small-context model) to summarize a PDF, it now reads excerpts from every page instead of only the first two. Before, it summarized just the cover and introduction and asked whether to read the rest.
• Questions about a specific topic or page still use the best-matching pages.
• Also includes the changes from builds 85 and 86.

Please choose LFM3, attach a multi-page PDF (or pick it when the model asks for a file) and ask "Summarize this document". The summary should cover the whole document.

## 2.1.3 (88) — 2026-10-31  [testflight-notes-en-US.txt]
• Under the hood: LFM3 models now run on a newer llama.cpp engine (b11960). It's needed for the upcoming LFM3-Omni model (video, audio and images). Nothing else changed.
• Includes the PDF summary fix from build 87.

Please compare with build 87, which you can still install from TestFlight: chat with LFM3, Lens with LFM3 VL, your other downloaded models, classifiers and voice. Report anything slower, different or broken.

## 2.1.3 (89) — 2026-10-31  [testflight-notes-en-US.txt]
• New optional model: LFM3 Omni 2B (about 1.56 GB, under Models → visual models). In this build it answers about photos, like LFM3 VL. Video and audio come in the next builds.
• LFM3 VL and your other models are unchanged.

Please download LFM3 Omni 2B, choose it as the visual model, and ask about a photo in chat and in Lens. Then switch to another model and check that it still works.

## 2.1.3 (90) — 2026-10-31  [testflight-notes-en-US.txt]
• Ask about videos: with LFM3 Omni 2B downloaded, pick a video from Photos or Files in chat. Omni watches up to 64 frames and listens to the soundtrack, then answers the question in the composer, or describes the clip if it's empty. Long clips are sampled evenly; a toast shows how many frames it used.
• Other models and photos work as before.

Please try a 10–30 second clip with speech: ask what happens and what is said. Also try a clip without sound and a longer clip.

## 2.1.3 (91) — 2026-10-31  [testflight-notes-en-US.txt]
• Lens clips: with LFM3 Omni 2B downloaded, Lens has a new Clip mode. Tap capture to record 6 seconds; Omni watches the frames and listens through the microphone, then answers the question you typed, or describes the clip. Allow the microphone for sound; without it, Omni uses the frames only.
• The other Lens modes and vision models are unchanged.

Please try Clip with someone talking or a sound playing, then switch back to Ask with your usual vision model.

## 2.1.3 (92) — 2026-10-31  [testflight-notes-en-US.txt]
• LFM3 Omni can now listen and speak (needs LFM3 Omni 2B):
  – Settings → speech-to-text → omni: hold-to-talk dictation transcribed by Omni.
  – Voice → LFM3 Omni: Omni's own female or male voice, in the reply's language (19 languages, including Turkish).
  – Voice conversation: with the LFM3 Omni voice, Omni also writes the replies, so one model stays loaded.
• Whisper, System, KittenTTS and Kokoro are unchanged and remain the defaults.

Please try dictation and a short voice conversation in English and in your own language.

## 2.1.3 (93) — 2026-10-31  [testflight-notes-en-US.txt]
• Fix: LFM3 Omni 2B is now listed in Models, so it can be downloaded (builds 89–92 hid it).
• Once it is downloaded, the Omni features from 89–92 work: photos and videos with their sound in chat, Lens → Clip, Omni dictation, the LFM3 Omni voice and voice conversation.
• Other models are unchanged.

Please download LFM3 Omni 2B (~1.56 GB) and attach a short video in chat.

## 2.1.3 (94) — 2026-10-31  [testflight-notes-en-US.txt]
• Fix: a chat no longer starts downloading a model that isn't on your iPhone (it showed "Preparing model" while fetching it). If the selected model is missing, the chat says so and offers the models you have; downloads start only from Models.
• Everything else is as in 93.

Please continue the checklist: pick LFM3 Omni 2B in the chat's model picker, then try a photo and a short video.

## 2.1.3 (95) — 2026-10-31  [testflight-notes-en-US.txt]
• Fix: PDF summaries now cover the whole document. The model gets text from every page instead of a few short slices, so LFM3 summarizes the file instead of listing its first pages.
• A first message of five words or fewer now becomes the chat title as is.
• Everything else is as in 94.

Please try the PDF again: attach it in a new chat with LFM3 and ask “Summarize document for me”.

## 2.1.3 (96) — 2026-10-31  [testflight-notes-en-US.txt]
• Fix: generated images now appear in the chat. When the assistant makes an image, it shows up in the conversation once it is ready, however long the image model takes to load, even if you have moved to another chat.
• While the image is being made, the chat shows the same live progress as Image studio.
• If you decline a tool (an image, a web search or a file), the assistant answers right away instead of asking for another tool.
• Everything else is as in 95.

Please try: ask the assistant to draw a picture. Then ask for an animated website background in HTML; if it offers to make an image, decline once and it should write the code.

## 2.1.3 (97) — 2026-10-31  [testflight-notes-en-US.txt]
• Fix: after the assistant makes an image, the chat model loads again by itself, so you can keep talking without loading it by hand.
• Fix: the next request should no longer repeat the last image (for example, asking for an HTML animation right after an image should now get you the code).
• Everything else is as in 96.

Please try: ask the assistant for a picture of a dog, wait for it, then ask it to write an animation in HTML.

## 2.1.3 (98) — 2026-10-31  [testflight-notes-en-US.txt]
• Fix: the assistant now makes an image only when you ask for one. Asking for code or text (for example an animated HTML background right after an image) gets you an answer instead of another picture.
• Everything else is as in 97.

Please try: ask the assistant for an image of an apple, wait for it, then ask it for an animated background in HTML.

## 2.1.4 (99) — 2026-10-31  [testflight-notes-en-US.txt]
• Fix: the assistant now makes an image only when you ask for one. Asking for code or text (for example an animated HTML background right after an image) gets you an answer instead of another picture.
• Same as build 98, now as version 2.1.4. Everything else is as in 2.1.3 on the App Store.

Please try: ask the assistant for an image of an apple, wait for it, then ask it for an animated background in HTML.

## 2.1.4 (100) — 2026-11-01  [testflight-notes-en-US.txt]
• Fix: opening Voice settings or tapping the System voice engine no longer freezes and closes the app. Apple voices now load in the background.
• Everything else is the same as 2.1.4 (99).

Please try: Settings → Voice settings, tap "tts engine", select Apple System Voice, then pick a voice and tap "preview voice".

## 2.1.4 (101) — 2026-11-01  [testflight-notes-en-US.txt]
New in this test build (App Store review still uses build 100):
• Voices: Supertonic 3 speaks 31 languages, Turkish included, with 10 voices; Paradee is a 9 MB English voice. KittenTTS and Kokoro now say "er" sounds (her, bird, water).
• Speech-to-text for hold-to-talk: "apple" (Apple's on-device model, no download), "parakeet" (25 European languages), "nemotron" (every app language), and Whisper tiny/small/large-v3-turbo. Whisper's engine is updated too.

Please try: Settings → Voice settings → tts engine → download Supertonic 3, pick a voice, preview it. Then download Nemotron in the voice catalog, set Settings → Voice → speech-to-text to "nemotron", and dictate in your language.

## 2.1.4 (102) — 2026-11-01  [testflight-notes-en-US.txt]
Fix: the Voices page showed no voices ("Voices · 0") even with voices installed. It now lists them as soon as they load. Please open Voices, pick a voice and start a conversation.

New in this test build (App Store review still uses build 100):
• Voices: Supertonic 3 speaks 31 languages, Turkish included, with 10 voices; Paradee is a 9 MB English voice. KittenTTS and Kokoro now say "er" sounds (her, bird, water).
• Speech-to-text for hold-to-talk: "apple" (Apple's on-device model, no download), "parakeet" (25 European languages), "nemotron" (every app language), and Whisper tiny/small/large-v3-turbo. Whisper's engine is updated too.

Please try: Settings → Voice settings → tts engine → download Supertonic 3, pick a voice, preview it. Then download Nemotron in the voice catalog, set Settings → Voice → speech-to-text to "nemotron", and dictate in your language.

## 2.1.5 (103) — 2026-11-04  [testflight-notes-en-US.txt]
New: Lens Live with LFM3 Omni. Omni keeps watching the camera and writes a short comment every few seconds, newest first, until you tap Stop.

Please try: download LFM3 Omni 2B under Models. Open Lens, choose Live in the mode bar (or the mode menu) and tap "Start live". Point the camera at a few different things and check that the comments follow. You can first type what to watch for, for example "Tell me when a person appears". Live should end when you tap Stop, when you leave Lens, and when the phone gets too warm.

Also in this build:
• Settings → Voice settings → "speak in lens" now works: Lens results and each Live comment are read aloud.
• Clip's button now says "Record".
• Live uses the camera only; Clip still records sound.

2.1.4 is on the App Store; this is a 2.1.5 test build.

## 2.1.5 (104) — 2026-11-04  [testflight-notes-en-US.txt]
Fix: Live comments were cut off after three lines. The Lens panel now shows the whole newest comment; tap the arrow for earlier ones.

New: Lens Live with LFM3 Omni. Omni keeps watching the camera and writes a short comment every few seconds, newest first, until you tap Stop.

Please try: download LFM3 Omni 2B under Models. Open Lens, choose Live in the mode bar (or the mode menu) and tap "Start live". Point the camera at a few different things and check that the comments follow. You can first type what to watch for, for example "Tell me when a person appears". Live should end when you tap Stop, when you leave Lens, and when the phone gets too warm.

Also in this build:
• Settings → Voice settings → "speak in lens" now works: Lens results and each Live comment are read aloud.
• Clip's button now says "Record".
• Live uses the camera only; Clip still records sound.

2.1.4 is on the App Store; this is a 2.1.5 test build.

## 2.1.6 (105) — 2026-11-05  [testflight-notes-en-US.txt]
Fix: Voice chat failed with "Error reading 'config.json'" when the chat model was a GGUF imported from Files (for example an LFM3 GGUF). Voice chat now loads it the same way chat does.

2.1.5 is on the App Store; this is a 2.1.6 test build.

## 2.1.6 (106) — 2026-11-08  [README.md]
# Token: Local AI Studio 2.1.6 (106) — attached to App Store version 2.1.6, not submitted

Answers the 1-star "Voice is broken" review (2026-11-06, iPhone 17, 3B/4B GGUF, live
2.1.5 (104)): voice stopped after a few turns, then the app crashed. No crash data was
available (ASC diagnostics empty for 104/100), so the causes come from reading the code.

Fixes in `478dffb` (on top of 105's imported-GGUF voice fix `8c956cc`):
- Apple voice lookup moved off the main thread (`SystemSpeechService.resolveVoice`); on
  iOS 27.2 the per-sentence `AVSpeechSynthesisVoice` lookup can block in TextToSpeech.
- 20 s deadline on the Apple speech render; a stalled render ends the reply's speech.
- Voice turns pass `onError`: a failed turn shows a toast instead of silence.
- Recognizer restarts back off (0.25 s → 2 s) when a request fails within 1 s; toast
  after 5 in a row (`SpeechDictationService.recognitionRetryDelay`, unit test added).
- Neural voices check `MemoryAdvisor.availableMemoryForModel` before loading next to the
  chat model and fall back to Apple Voice without overwriting the saved voice choice.
- Voice turns use `forceNoThinking: true`.

- TestFlight: uploaded 2026-11-08, **VALID**, build ID `59086453-7d80-4219-b71a-c1b097048fea`,
  internal "Test" group. What to Test = the version's What's New, in 11 locales.
- App Store version 2.1.6 `a4a2b748-8e12-4097-b113-62455de8ffc3` (PREPARE_FOR_SUBMISSION,
  manual release), build 106 attached. Text in `AppStoreMetadata/TokenAI-2.1.6`.

## 2.1.6 (107) — 2026-11-08  [README.md]
# Token: Local AI Studio 2.1.6 (107) — replaces 106 on App Store version 2.1.6, not submitted

Builds on 106 (`478dffb`) with the voice findings a sibling CodeLens session found for the
same 1-star review, ported in `bb31b89`:
- Playback queue released when the engine stops or the playhead stalls for 3 s
  (`AudioPlaybackService.waitUntilQueueDrained`, `.AVAudioEngineConfigurationChange`).
  Streamed TTS goes through `schedule()`, which had no watchdog.
- Dead-mic watchdog in the VAD loop (engine stopped while listening → rebuild, 1/s);
  one-shot Test audio / Replay sets `.speaking` so it doesn't fire under them.
- `suspendForBackground()` from `LifecycleController.onBackground`, before generation is
  cancelled; "Try again" continues with the same history.
- Voice replies capped at min(setting, 512) tokens.
- Only the selected neural voice stays loaded (Omni excluded).
- `sanitizedHistory`: empty assistant turns dropped, back-to-back user turns merged.
- One 600 ms mic retry on start; transcript cleared on a call interruption; "Match chat"
  restores the chat model.
Already true here, not ported: loads never download (CodeLens #7), operation/turn tokens
(#8, #10), downloaded-only voice model picker (#13).

- TestFlight: uploaded 2026-11-08, **VALID**, build ID `2b71d58c-7f0c-4d8b-8c88-16287296dfea`,
  internal "Test" group, What to Test in 11 locales.
- App Store version 2.1.6 `a4a2b748…` now has build 107 attached (read back). What's New
  extended for 107 in 11 locales an

## 2.1.7 (108) — 2026-11-09  [testflight-notes-en-US.txt]
Voice mode fixes on top of 2.1.6 (107):
• The voice screen no longer closes by itself after an audio interruption. After a call or Siri, tap Resume.
• A neural voice that isn't downloaded or fails to load now falls back to Apple Voice (with a notice) instead of blocking voice mode or going silent.
• If speech stalls after a reply, the mic comes back within 15 seconds. The mic also waits for the reply to finish playing, so it doesn't hear itself.
• JSON mode in Settings no longer affects voice replies.
• Voice engines screen redesigned: one card per engine, "in use" check, size shown, confirmation before downloading, progress bar, unavailable models folded away. Picking a KittenTTS size now sticks; speech-recognition models can be selected for hold-to-talk.
• Large downloads no longer risk the app being closed when they finish.

Please try: a voice chat of several turns; switch to AirPods mid-reply; leave and reopen the app; change the voice engine.

## 2.1.7 (109) — 2026-11-10  [testflight-notes-en-US.txt]
Model management and languages, on top of 2.1.7 (108):
• French, Portuguese, Italian, Greek, Romanian, Russian, Simplified Chinese and Korean now have translations for the Models, Settings, chat and Lens screens (about a quarter of the strings were translated before). Screens built directly in the app, such as Storage Cleanup, the coding workspace and Diagnostics, are still in English in this build.
• Image-model downloads can be cancelled from Models, Downloads and Image studio.
• Storage Cleanup lists image, Core AI and classifier models too, and leaves an image model alone while it is still downloading.
• Downloads show how much has transferred and roughly how long is left.
• A gated model that needs a Hugging Face token: Resume opens the token sheet, then retries.
• Model search keeps "Search Hugging Face" available while you type; Import shows that it is working.
• Deleting the Lens model that is loaded now frees its memory.

Known in this build: Greek and Russian sidebar names such as "Στούντιο εικόνων" are cut off. In Storage Cleanup, "Partial downloads" starts ticked and clearing it restarts paused downloads, and the result message can say "Storage cleaned" when a model could not be removed.

Please try: switch the app language to one of the eight and look through Models, Settings and chat; start an image-model download and cancel it; open Storage Cleanup (untick Partial downloads if you have paused downloads); watch the time-left label on a model download.

## 2.1.7 (110) — 2026-11-10  [testflight-notes-en-US.txt]
Fixes and more languages, on top of 2.1.7 (109):
• Many more screens are now translated in French, Portuguese, Italian, Greek, Romanian, Russian, Simplified Chinese and Korean: Storage Cleanup, Hugging Face search and token, Core AI packs, the voice and assistant pickers, Local API server, Knowledge Base, User Guide, the coding workspace and the permission prompts. Diagnostics, the voice validation tools, parts of the GitHub workspace and toast messages are still English.
• The sidebar switches to two columns when names such as "Студия изображений" or "Στούντιο εικόνων" would not fit three, so they are no longer cut off.
• Storage Cleanup: "Partial downloads" now starts unticked (clearing it restarts paused downloads). It waits for removals to finish and tells you when a model could not be removed instead of saying "Storage cleaned".
• Model downloads no longer re-read files from disk on every progress update.
• Cancelling an image download while that model is generating now explains why nothing happens, and the token sheet retries a download only after you save a new token.

Please try: switch to Russian or Greek and open the sidebar; open Storage Cleanup and remove a model; start and cancel an image-model download; look through Settings, Models and the coding workspace in French or Korean.

## 2.1.7 (111) — 2026-11-14  [testflight-notes-en-US.txt]
Fixes from a code audit, on top of 2.1.7 (110):
• Local API Server: a client that reuses its connection (the OpenAI and Anthropic SDKs, Python requests, most coding agents) no longer has every second request hang for 30 seconds.
• "Wipe all on-device data" now also stops downloads in progress, so a model that was downloading does not come back afterwards.
• If you leave the app while a web lookup, document search or image is still being prepared, the prompt returns to the input box instead of the model starting in the background.
• Web pages larger than 2 MB are refused while loading rather than after the whole page was downloaded.
• Lens captions on LFM3 vision models no longer repeat-penalise words from the previous caption, and Lens Live stops when you tap Stop while the model is busy.
• Voice: a turn that never got a reply (model still loading, or interrupted) no longer stays in the transcript with an empty answer.
• A chat keeps its newest five unsent drafts.

Please try: point an API client at the Local API Server and send several requests in a row; start a model download and then wipe all data; send a message with web search on and switch apps straight away; take several Lens captions in a row; start voice mode right after launch, before the model has loaded.

## 2.2 (116) — 2026-11-19  [testflight-notes-en-US.txt]
Design pass and fixes, on top of 2.1.7 (111):
• One spacing, corner and text scale across the app. Home rows line up with their headers, Models cards and headers share one edge, the sidebar grid fills every row, and icons grow with your text size.
• Bigger tap targets: the Use button in Models, the sidebar Search and Settings buttons, and Image studio prompt chips are now 44 pt.
• Lens keeps the prompt you pick in Prompt and capture options (for example Review code) instead of resetting it on every capture.
• Ending a minimized voice conversation from the bar now asks first. The "Talk to Token AI" shortcut starts a conversation.
• A photo that can't be opened, or an image model that can't be deleted, now shows a message.
• "New chat", "Search chats" and "On device" are used everywhere for the same things.

Please try: pick Review code in Lens prompt options and take two captures; end voice from the bottom bar; open Models, Settings and the sidebar at a large text size; run the "Talk to Token AI" shortcut.

TOTAL 31
