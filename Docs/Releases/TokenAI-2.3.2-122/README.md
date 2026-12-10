# Token AI 2.3.2 (122) — OpenMono technical typeface

Build **2.3.2 (122)** was uploaded to App Store Connect on 2026-12-02 for
TestFlight distribution, with `en-US` "What to Test" notes attached. Nothing
was submitted for App Store review. The 2.3.2 train was still open
(`PREPARE_FOR_SUBMISSION`), so the same marketing version carried a higher
build number (121 → 122).

## Why OpenMono (hybrid adoption)

Chat code blocks, tool-approval detail text, and every `T.mono`/`KMono`
technical label now render in **OpenMono** — an Iosevka-based open-source
monospace family (SIL Open Font License 1.1) from `anomalyco/openmono`
(v1.000). Prose, chat body, and UI chrome keep SF Pro, so reading flow and
Dynamic Type behavior are unchanged. This keeps the terminal-technical
character where it earns its place without paying monospace costs
(truncation, localization fallback gaps) in prose.

## What changed

- **Fonts bundled:** `OpenMono-Regular/Medium/SemiBold/Bold.ttf` under
  `IOSLocalLLM/Fonts`, registered via `UIAppFonts` in `project.yml`
  (`info.properties` — not hand-edited into the plist) and a
  `buildPhase: resources` entry.
- **Theme switch:** `KoduTheme.mono()` (`IOSLocalLLM/Models/KoduTheme.swift`)
  now returns `Font.custom("OpenMono", size: size, relativeTo: semantic(size))`
  with `.weight()` — Dynamic Type scaling preserved, family faces resolved.
- **Code path:** `CodeBlock.swift` header label (caption) and `SourceLines`
  (footnote) plus `AssistantActivityCards.swift` tool-approval detail moved
  from `.system(design: .monospaced)` to OpenMono.
- **Attribution (in-app):** new "Typeface" category in
  Settings → Legal → Open-source & Attributions (OpenMono, SIL OFL 1.1,
  source + license links); category added to the `AttributionsView` order
  list so it renders.
- **Attribution (bundle):** full license text at
  `LICENSES/OpenMono-SIL-OFL-1.1.txt`, copied into the app by the existing
  third-party-notices build phase.
- **Compliance bookkeeping:** `SBOM.spdx.json` package entry (SPDX `OFL-1.1`,
  version 1.000, purl `pkg:github/anomalyco/openmono`), CHANGELOG 2.3.2
  typography entry, build number 122 across all three targets in
  `project.yml`.

## Checked before upload

- `scripts/validate_open_source.sh` (repository hygiene + SBOM/codemeta/CITATION/CHANGELOG version gates)
- `python3 scripts/verify_appstore.py --source` and `--distribution` on the exported payload
- `python3 -m unittest discover -s scripts/tests` (37 tests, 0 failures)
- `swift test --package-path Packages/VoiceAgentOrb` (25 tests, 0 failures)
- Fonts + `UIAppFonts` verified present in the built `.app` before archiving
- Signed distribution IPA: `unzip -tq` clean, `verify_appstore.py --distribution` passed
