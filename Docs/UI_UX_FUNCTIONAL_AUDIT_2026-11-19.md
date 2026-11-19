# UI, UX and functional audit — 2026-11-19

Target: the shipping branch `lfm3-omni` (`/Users/m/Desktop/OnDeviceMax-omni`, Token AI 2.1.7 (115)).
Read-only. Nothing was changed in that worktree.

Method:

- **UI (measured).** A script counted every hard-coded spacing, padding, frame, corner radius and font size in `Packages/OnDeviceUI/Sources` (the shell) and `IOSLocalLLM/Views` (host screens). The QA/NativeUI review host ran on a new iPhone 17 Pro simulator (402 × 874 pt). Positions below come from accessibility frames converted to points, not from screenshot pixels.
- **UX and functional.** Three Haiku agents read the code (package UX; package logic; host ↔ package wiring). I checked each finding they reported against the source before keeping it. Findings I could not confirm are listed separately.

Not covered: anything that needs a phone (Core AI inference, camera, audio). The production Settings, Device and API server screens are host views that the QA harness does not render, so only their code was measured.

## Fix first

1. **Lens preset overwritten on capture** (functional, High): 6 of 10 prompt presets can be picked but are never used.
2. **Tap targets under 44 pt**: Models "Use" 28 × 18, Language menus 34, menu button ~32 × 36, drawer Settings/Search 42, image prompt chips 36.
3. **One spacing and type system**: collapse 14–28 distinct spacing values to 7, 10 radii to 5, 4 secondary text sizes to 2, and replace 198 fixed font sizes with text styles. Start with `SettingsView.swift`, `LocalAPIServerView.swift` and `CodingAssistantView.swift` (499 literals between them).
4. **Two text rails (16 and 28)** instead of eight, so lists, cards and headers line up across Home, drawer, Models, Voice and Settings.
5. **Voice End confirmation**, Lens stale Record mode, Lens Live/Clip voice gate, silent photo-import failure.
6. **One word per concept**: Chats / New chat / On device / Assistant / Use.

---

## 1. UI: the numbers

The package already has a 4-pt token system (`ODLayout`, `ODTheme.swift`). The host has two more (`StudioTokens.swift`: `StudioSpacing`, `StudioRadius`; `KoduTheme`). Most code uses none of them.

| | Shell package | Host screens |
|---|---|---|
| Token references | 333 | 568 |
| Hard-coded `spacing:` values | 102, **14 distinct** | 733, **21 distinct** |
| Hard-coded `.padding()` values | 41, 12 distinct | 720, **28 distinct** (incl. 2.5, 7, 9, 11, 13, 15, 19) |
| Corner radii in use | **10 distinct** (2, 9, 12, 14, 16, 18, 20, 22, 24, 30) | 11 distinct (4–40) |
| Fixed `.system(size:)` fonts (do not scale with Dynamic Type) | 7 | **191, 20 distinct sizes** (8, 8.5, 9, 10, 11, 12, 13 …). Correction during the fix pass: almost all of these size SF Symbol icons, not text; host text already uses scaling styles via `KoduTheme` (`T.sans`/`T.mono`). |
| Text styles used | 9 of 11 | 10 of 11 |

`StudioSpacing` is defined (4/8/12/16/20/24) and used **6 times** across the host, against 1,453 literal spacings and paddings. Top offenders by literal count: `SettingsView.swift` 251 (41 fixed font sizes), `LocalAPIServerView.swift` 137, `CodingAssistantView.swift` 111 (the production chat screen), `AssistantModelPickerView.swift` 100, `HFSearchView.swift` 91.

### Measured on screen (points)

**Leading text rails.** One app should have one or two. It has eight:

| Screen | Where text starts |
|---|---|
| Home list | header 16, row title 24, search glyph 28, toolbar glyph 22 |
| Drawer | tiles 16, "Recents" and rows 28, title "Token AI" 72 |
| Chat thread | 20 |
| Models | cards 16, "Downloaded" header 20, card content 30 (14-pt card padding) |
| Settings | appearance toggle 16 (flush, subtitle clipped), Language 32, Models/Voice icon 33 |
| Voice | rows 16 (no inner inset) |
| Image studio | prompt 32 |

The same title-plus-subtitle row is drawn three ways: Home 68 pt tall with text at 24, drawer 58.5 pt with text at 28, Voice 68 pt with text at 16.

**Vertical rhythm (Models, top to bottom).** Gaps between consecutive blocks: 22, 18, 10.5, 18, 9 pt. Home: search → first header 18 pt; between sections 32 pt.
**Chat thread.** Every block is about 24 pt from the next: title, meta line, status, answer, speed, action row. Equal gaps make the speed line and actions look as separate from the answer as the next message is. Related items need a smaller gap than unrelated ones.

**Control heights in use:** 32 (segmented), 34 (Language menu, Voice language menu), 42 (drawer Settings and Search), 44, 50 (Import/Downloads), 52 (drawer New chat), 54 (Start conversation). Primary buttons alone come in 50, 52 and 54.

**Tap targets under 44 pt:** Models "Use" button **28 × 18** (`ODModelsView.swift:641`, plain text button with no minimum frame). Settings Language row 34 pt. Voice language menu 34 pt. Drawer Settings and Search buttons 42 × 42.

**Optical alignment.** Chat response actions (copy, speak, regenerate, more) sit in 44-pt frames that start on the 20-pt text rail, so the glyphs start about 13 pt to the right of the answer text above them.

**Grid that doesn't divide.** The drawer has 7 workspace tiles in 3 columns, leaving "API server" alone on the third row.

**Colour leaks.** In Settings, Storage and Diagnostics rows render in system blue (their `Label`s have no `foregroundStyle`, unlike Models and Voice above them), and the Close button is a blue filled circle. The shell is otherwise monochrome ink. Their separators also start at 33 pt while the Models/Voice separator starts at 72 pt. `ODModelsView.swift:436-437` hard-codes `Color(red: 0.043, green: 0.047, blue: 0.063)` and `Color.white.opacity(0.14)` for vendor plates instead of a palette colour.

**Corner radii not concentric.** Model cards (`ODModelsView.swift:556`) have a hard-coded radius of 20 and 14-pt padding, so the vendor plate inside should have radius 20 − 14 = 6; it has 14. The cards also use `secondarySystemGroupedBackground` instead of `ODPalette.surface`, and don't use the existing `ODLayout.bubbleCorner` (20) token.

**Two composers.** Chat: model chip on the top row; +, text, 36-pt send circle on the bottom row; text at 72 pt. Image studio: text on top at 32 pt; model chip and a 50-pt "Create" pill on the bottom row.

**Type scale.** Secondary text uses four sizes within 4 pt: `subheadline` 15 (56 uses), `footnote` 13 (42), `caption` 12 (45), `caption2` 11 (8). Steps of 1 pt (ratio 1.08) are below what people notice as a different size, so they read as inconsistency rather than hierarchy. `ODReasoningBlock` sets reasoning text at a fixed 14 pt (`.system(size: 14)`, lines 61 and 75), so it ignores Dynamic Type while the answer below it scales.

**What already works:** 16-pt page inset on Home, Models, Voice and the drawer; drawer tiles on an exact 8-pt gutter; list rows at 68 pt (17 × 4); Models reflows to one column at accessibility sizes.

### Proposed system ("mathematically designed")

One base unit, a few closed scales, and two rules. Everything else is derived.

- **Unit** `u = 4 pt`.
- **Spacing scale** (u × 1, 2, 3, 4, 6, 8, 12): **4, 8, 12, 16, 24, 32, 48**. Use: 4 inside a label (icon ↔ text, title ↔ subtitle), 8 between items of one group, 12 card inner vertical padding, 16 page inset and card padding, 24 between groups, 32 between sections, 48 empty-state breathing room. Retire 1, 2, 3, 5, 6, 10, 14, 18, 20, 22.
- **Proximity rule:** the gap inside a group is at most half the gap between groups (8 vs 24 in the chat thread; 8 header → content vs 24 → next section).
- **Rails:** text starts at **16** (page edge, headers, plain lists) or **28** (= 16 + 12, content inside a filled card or row). Icon-only buttons are offset by −(44 − glyph)/2 so their glyph sits on the rail.
- **Type ramp** (iOS text styles only, about ×1.2 per step): `caption` 12 → `subheadline` 15 → `body`/`headline` 17 → `title3` 20 → `title` 28 / `largeTitle` 34 for page titles. Stop using `footnote`, `caption2` and `callout` for UI text, and replace every `.system(size:)` with a text style (keep fixed sizes only for illustrations such as the "Aa" appearance preview).
- **Control heights:** 44 (every tappable thing: icon buttons, chips, menus, rows' minimum) and 52 (primary buttons, 13u). Nothing else.
- **Radii:** 8 (badges, small chips), 12 (icon plates, thumbnails), 16 (cards), 24 (panels, sheets), capsule (buttons, pills). Nested shape radius = outer − padding, never below 4.
- **Grids:** tile counts must fill their rows (drawer: 2 × 4 with one more tile, or 4 + 3 split into Create / Manage rows).
- **One token source:** fold `StudioSpacing`/`StudioRadius` into `ODLayout` (the package is the source of truth), and add a lint step that fails on new numeric literals in `.padding`, `spacing:`, `cornerRadius:` and `.system(size:)`.

---

## 2. UX

Paths are relative to `Packages/OnDeviceUI/Sources/OnDeviceUI` unless they start with `IOSLocalLLM/`. Each item was checked in the source.

### Dead ends and missing feedback

| Sev | Finding | Where |
|---|---|---|
| Medium | **Ending voice is one tap, no confirmation.** The minimized voice accessory shows on every workspace; its "End" button sends `.endVoiceSession` straight away, so a stray tap ends the conversation. | `Views/ODWorkspaceBottomBar.swift:88` |
| Medium | **"Browse image models" leaves the picker sheet open.** It sends `.openImageModelPicker` without setting `modelPickerPresented = false`, so the host navigates underneath a sheet that stays up. The row tap a few lines below does close it. | `Views/ODImageStudioView.swift:187` |
| Medium | **Voice button leaves the chat even when voice can't start.** It sets `selectedTab = .voice` first and checks `canStartVoice` after. | `Views/ODChatView.swift:201-202` |
| Medium | **Lens says "You can stop at any time" when no Stop button is shown.** The hint appears after 15 s regardless of `canStop`; the button is drawn only `if canStop`. | `Views/ODLensView.swift:394, 405` |
| Medium | **Pause and Cancel can be missing on a running download.** The list's Download button falls back to `store.capabilities.modelCommands`, but the progress footer, Downloads sheet and detail sheet fall back to `[]`. If the host sets only capability-level commands, a download started from the list can't be paused or cancelled there. | `Views/ODModelsView.swift:263` vs `599, 605` |
| Low | **Device fallback screen has a Done that does nothing and no menu button.** Only the package fallback `ODSystemView` is affected; production passes `NativeDeviceView(onOpenMenu:)`. It still shows in QA. | `Views/ODSystemView.swift:69`, `ODWorkbench.swift:222` |
| Low | **Copy from a message's context menu gives no feedback** (no haptic, no "Copied"). | `Views/ODChatView.swift:361` |
| Low | **New chat is dimmed while a reply streams, with no reason given.** | `Views/ODChatView.swift:141` |

### Naming (same thing, different words)

| Concept | Names in use |
|---|---|
| The conversation list | "Chats" (title, search), "Search conversations" (drawer), "Your conversations" (empty state) |
| Start a chat | "New chat" (drawer, home, empty state), "New conversation" (chat toolbar, `ODChatView.swift:136`) |
| Models on the phone | "On device" (segment), "Downloaded" (section), "Installed" (card, detail sheet) |
| The text model role | "Chat" ("Open Chat"), "Assistant" ("Use in Assistant", "Assistant model required"), "AGENT" tag (`ODChatActivity.swift:196`) |
| Load a model | "Use", "Use model", "Load model", "Select model", "Load <name>" |
| Developer terms on user screens | "Core AI packs", "runtime unavailable", "Execution", raw "Source identifier" |

Pick one word per row: Chats / New chat / On device / Assistant / Use.

### Localization gaps

- Lens status: `Text(cond ? name : "Vision model required")` resolves to a plain `String`, so the English literal is shown in every language even though the catalog has the key. Same for "Choose a model to analyze images". `Views/ODLensView.swift:110-116`
- Voice accessory status `"\(micState) · \(…"Audio on" : "Audio muted")"` has no catalog key, and `micState` is a plain English string. `Views/ODWorkspaceBottomBar.swift:76`
- Interruption reasons such as "Sending a chat message" are raw English interpolated into a localized sentence. `State/ODStore.swift:166`

### Accessibility

- Menu button label is a fixed 20 × 20 frame with no minimum hit size; the toolbar renders it at about 32 × 36 pt (measured). `Components/ODComponents.swift:311`
- Image studio example-prompt chips: `.frame(minHeight: 36)`. `Views/ODImageStudioView.swift:354`
- Reasoning text fixed at 14 pt (see section 1).
- The row hint "More actions are available." is read even when pinning is disabled. `Views/ODConversationsHome.swift:216`

---

## 3. Functional

Production reach matters here: the real chat screen is the host's `IOSLocalLLM/Views/CodingAssistantView.swift`. The package's `ODChatView` is only the fallback (and what QA shows). The package's composer, Lens, Models, Voice and drawer are used in production.

### Package logic

| Sev | Finding | In production? | Where |
|---|---|---|---|
| Medium | **Lens can stay in a mode that's no longer offered.** Pick Record with the Omni model, then remove the model: `canRecordLensClips` turns off and the Record segment disappears, but `store.cameraMode` stays `.clip`. Nothing resets it, so the shutter still says Record and sends `capture(mode: .clip)`. | Yes | `Views/ODLensView.swift:321` (visibleModes), `252` (capture); host sets the flag at `IOSLocalLLM/Services/ODBridge.swift:543` |
| Medium | **Auto-scroll never turns back on after a drag.** Any drag sets `followsLatestMessage = false`; only the Latest button, sending, New chat or switching chats set it back. Scrolling back to the bottom by hand leaves the stream un-followed. | Fallback chat only | `Views/ODChatView.swift:63-69` |
| Low | **A disabled "Send message" arrow is drawn beside Stop while responding.** VoiceOver reads two buttons, and the `chat.composer.send` identifier exists twice in UI tests' eyes. | Yes (host uses `ODComposer`, `CodingAssistantView.swift:2167`) | `Components/ODComposer.swift:155-160` |
| Low | **Voice accessory drawn twice when the sidebar is pinned** (iPhone Duo inner display / wide windows): once in the drawer, once in the workspace bottom bar, both with `session.return` / `session.end`. | Wide layouts | `Views/ODConversationDrawer.swift:24`, `Views/ODWorkspaceBottomBar.swift:48` |
| Low | **"Manage model storage" isn't gated on `canManageStorage`**, unlike the same action in Device. Before the host installs its routes the tap does nothing. | Brief window at launch | `Views/ODModelsView.swift:126` vs `Views/ODSystemView.swift:48` |
| Low | **"Imported on this device" never shows.** The check tests `metadata.hasPrefix("local/")`, but `local/` is the id prefix; the host passes a human subtitle as metadata (`ODBridge.swift:262`). Visible effect not confirmed on device. | Yes | `Models/ODModels.swift:103` |
| Low | **Model sort has no tie-breaker**, so two models with the same name can swap places between renders. | Yes | `Views/ODModelsView.swift:44-45` |
| Low | **Attachment thumbnails are decoded on the main actor** (`CGImageSourceCreateThumbnailAtIndex` inside a main-actor `.task`); a large photo stalls typing. Image studio already uses `Task.detached` for the same work. | Yes | `Components/ODComposer.swift:354` |

Checked and fine: double-send is blocked host-side (`isGenerating` includes `submissionPreparing`); Use on image/classifier models routes by id in `ODBridge`.

### Host ↔ package wiring

| Sev | Finding | Where |
|---|---|---|
| High | **Lens prompt chosen in "Prompt and capture options" is overwritten on every capture.** The sheet offers 10 presets; the workbench mode picker has 4 (Ask, Translate, Scan, Solve). Each capture writes the mode's preset back to `lensPromptPresetID`, so Short, Detailed, What's on screen, Review code, Explain UI and Find errors can be picked but are never used. The user sees no sign their choice was dropped. | `IOSLocalLLM/ContentView.swift:583-584`, `IOSLocalLLM/Views/LensPromptPresetSheet.swift:67`, `IOSLocalLLM/Services/AnalysisService.swift:575-576` |
| Medium | **Lens Live and Clip skip the "end voice conversation?" gate.** `ODStore.send` gates `.analyzeLens` but `.capture` falls to `reason = nil`. With voice running, Live/Clip unload the assistant runtime and Clip opens a second recorder on the shared audio session. Only in builds with `LFM3_OMNI` set (empty by default in `project.yml`). | `State/ODStore.swift:161-172`, `IOSLocalLLM/ContentView.swift:570-578` |
| Medium | **A Lens photo that fails to load is dropped silently** (`try? loadTransferable`, no toast). iCloud-only originals hit this. | `IOSLocalLLM/ContentView.swift:405-406` |
| Low | **Image-model delete ignores a removal error** (`try? removeItem`), then refreshes as if it worked. Other delete paths show a toast. | `IOSLocalLLM/Services/ImageGenerationService.swift:377` |
| Low | **"Talk to Token AI" Shortcut opens the Voice library instead of starting a conversation**, though its description says it opens one. | `IOSLocalLLM/Models/AppBridge.swift:107`, `IOSLocalLLM/Services/Intents/IOSLocalLLMAppIntents.swift:115` |
| Low | **Unused host routes** (`beginVoiceSession`, `addAttachment`, `openModelsTab`). `ODBridge` starts voice itself, so the `ContentView` copy would skip the `startingVoice` guard if anyone wired it. Delete them. | `IOSLocalLLM/ContentView.swift:522, 552, 560` |

Checked and fine: camera demand stops for tab change, drawer, voice cover, sheets and backgrounding; every `ODWorkbench` closure is passed; chat, image, classifier and dictation all use the interruption gate; other deletes and downloads surface errors.

---

## Not confirmed / dropped

- "Delete conversation has no confirmation" (UX agent): the host confirms it (`CodingAssistantView.swift:1806`, `showClearConfirm`). Dropped.
- "Device workspace Done does nothing": only the package fallback; production uses `NativeDeviceView` with a menu button. Kept as Low.
- Package `ODSettingsView` appearance binding drifting from `AppSettings`: production always passes host `SettingsView`, so it's never shown. Not listed.

---

## Fix pass (same day)

Branch `ui-audit-fixes` off `lfm3-omni`, worktree `/Users/m/Desktop/OnDeviceMax-uifix`. Not committed. I wrote exact change specs; Haiku agents applied them; I reviewed every diff and corrected four agent choices. Host literals were rewritten by a deterministic script (`scratchpad/host_tokens.py`) and reviewed by a Haiku agent.

| Phase | What changed |
|---|---|
| 1 Functional | Lens preset kept when it belongs to the chosen mode, seeded at launch and synced from the prompt sheet; stale Record/Live mode reset; Lens Live/Clip go through the voice gate; photo-import and image-delete failures show a toast; voice End asks first; "Browse image models" closes its sheet; download Pause/Cancel use the same command fallback everywhere; storage row gated; model sort tie-breaker; thumbnails decoded off the main actor; auto-follow returns at the bottom; single voice accessory when the sidebar is pinned; "Talk to Token AI" starts a session; three unused host routes removed; interruption reason, Lens status and voice status localized. |
| 2 Targets / a11y | "Use" button 44 × 44 (was 28 × 18); drawer icon buttons 44 (was 42); prompt chips 44 (was 36); reasoning text scales (was fixed 14 pt); copy gives a haptic; "More actions" hint only when pinning exists; settings fallback rows aligned and ink-coloured. |
| 3 Naming | "New chat", "Search chats", "On device" (existing catalog keys only, so translations are kept). |
| 4 Package layout | Closed scales in `ODLayout` (spacing 4/8/12/16/24/32, radius 8/12/16/20/24, `cardInset` 12); Home rows on the 16-pt rail with their headers; Models header and cards on the 28-pt rail; concentric vendor plates (20 − 12 = 8); drawer rows always fill the width; one live-mark size; secondary text on caption 12 / subheadline 15 only; messages separated by 24, parts of a message by 8. |
| 5 Host | 1,557 literals → `StudioSpacing`/`StudioRadius` tokens (755 values moved, ties rounded down); 126 free-standing icon sizes now follow text size; 51 icons inside fixed tiles kept fixed. |

Kept on purpose: the disabled send arrow beside Stop (a UI test asserts it); "Your conversations" (no translated key for a replacement); "Installed / Not installed" status pair; the composer's documented geometry; system toolbar button sizes; the "Imported on this device" check (switching it would hide quantization metadata).

Correction to section 1: the host's 191 fixed font sizes were almost all icon sizes; host text already scaled through `KoduTheme`.
