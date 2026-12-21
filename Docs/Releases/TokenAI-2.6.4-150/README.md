# TokenAI 2.6.4 (150) — Full-spec MCP client, LocalMCPKit & Linux VM / bridge packs

App Store version `2.6.4` (`b608574b-e75c-4ad6-93aa-cb69ca79a103`, `PREPARE_FOR_SUBMISSION`) with build `150` attached and `en-US` TestFlight "What to Test" notes updated. Source commit: `460e6d886dae7964a8c3ac5976193970878960cc`.

## What changed on top of 149

- **Full-spec MCP client** (`2026-07-28` stateless `server/discover` & MRTR back through `2025-11-25`, `2025-06-18`, `2025-03-26`, and `2024-11-05` legacy HTTP+SSE fallback) with OAuth 2.1 (`PKCE S256`, RFC 9728 / RFC 8414 / OIDC, CIMD / DCR), device-only Keychain storage, default-off global switch, per-chat server selection, and approval/elicitation/sampling sheets.
- **Vendored `LocalMCPKit` v1.0.0** (`Packages/LocalMCPKit/`): `_mcp._tcp` Bonjour discovery, `vzrmcp://` / `mcp://` / QR pairing review sheet, Policy Firewall `require_approval` ticket extraction and `/api/v1/approvals` monitoring with one-tap retry, and bundled MIT license in `THIRD-PARTY-NOTICES.txt`.
- **Audited `vzrmcp` capability packs**:
  - `linux_vm`: pack-aware prompt guidance, structured `MCPLinuxVMCard` inline transcript cards, server inspector Start/Stop/Status controls, live `MCPLinuxVMStageCard` above composer, and full-screen `MCPLinuxVMZoomSheet` with pinch-zoom and explicit 2-minute confirmed browser control.
  - `model_vm`: `/api/v1/models` inspector with download progress/specs/Start/Stop and explicit **Add as API provider** (`APIProviderKind.linuxVM`, consent required before chatting).
  - `phone`, `mac_workspace`, `web`: pack-aware prompt rules, live phone preview frame with normalized `0..1000` overlays/redactions, HTTP `423` secure-screen wipe, scene-phase privacy masking, and bounded on-device Vision OCR.

## Verification

- `./scripts/validate_open_source.sh` (1,596 keys, 14 languages; 29 brand icons; repo hygiene) — passed.
- `python3 scripts/verify_appstore.py --source` — passed.
- `./scripts/build_qwen4_runtime.sh --check` — passed.
- `swift test --package-path Packages/LocalMCPKit` — 4/4 passed.
- `swift test --package-path Packages/VoiceAgentOrb` — 25/25 passed.
- `QA/NativeUI` `HostContracts` (`MCPClientContractTests` + `APIProviderHTTPTests`) — 26/26 passed.
- `QA/NativeUI` `NativeUIFlows/MCPFlows` — 4/4 passed (including `testLinuxVMZoomSheetAndControlConfirmation`).
- `xcodebuild build-for-testing` (`TokenAI`, generic iOS) — `** TEST BUILD SUCCEEDED **`.
- Signed export: `ONDEVICE_APPSTORE_XCODE_BUILD=27C47 ./scripts/build_appstore.sh --enable-pcc --qwen4 PUH4GMFV56` — `verify_appstore.py --app`, `verify_foundationmodels_symbols.sh` (176 symbols, 0 missing/deprecated), and `verify_appstore.py --distribution` passed.
- App Store Connect:
  - Build ID `8d65d44a-5ab1-4d99-be22-120ce43b71a2`, `processingState=VALID`, `internalBuildState=READY_FOR_BETA_TESTING`, `externalBuildState=READY_FOR_BETA_SUBMISSION`, `usesNonExemptEncryption=false`.
  - Attached to App Store version `2.6.4` (`b608574b-e75c-4ad6-93aa-cb69ca79a103`, `PREPARE_FOR_SUBMISSION`); not submitted for App Review.
  - `en-US` TestFlight "What to Test" notes updated.

## Artifact

- IPA: `build/appstore/2.6.4-150/export/TokenAI.ipa` (`100,663,471` bytes)
- SHA-256: `cfe90d5a2a876a5991671984a8ec0cdf938592b9fd55ff1a6974f21c504704ca`
- Source commit: `460e6d886dae7964a8c3ac5976193970878960cc`
- Upload receipt: `upload-receipt.json`
- TestFlight notes: `testflight-notes-en-US.txt`
