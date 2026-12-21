# TokenAI 2.6.4 (151) — MCP pairing Bearer token validation & QR re-pairing

App Store version `2.6.4` (`b608574b-e75c-4ad6-93aa-cb69ca79a103`, `PREPARE_FOR_SUBMISSION`) with build `151` attached and `en-US` TestFlight "What to Test" notes updated. Source commit: `c89ef9875ab81bf57fd9bf6f7b0e0903a7bdaca0`.

## What changed on top of 150

- **Bearer token normalization & validation**: `MCPServerStore.normalizedBearerToken(_:)` trims whitespace and strips accidental leading `"Bearer "` prefixes (including bare `"Bearer"` → `""`). `MCPServerEditorView.save()` blocks saving a `.bearerToken` server without a token (unless keeping an existing Keychain token for the same endpoint) and auto-parses any unparsed `pairingInput` on Save.
- **Accurate auth status & recovery UI**: `MCPConnectionStatus.displayLabel(authMode:hasCredentials:)` distinguishes `"Sign in required"` (OAuth 2.1 / `resource_metadata` challenge) from `"Bearer token required"` / `"Token rejected — update token"` / `"Authentication required"`. Server detail view adds an inline action to add/update the Bearer token or scan a pairing QR code for non-OAuth `.authRequired` servers.
- **Direct QR scanner & re-pairing**: `"Scan QR / Pair local hub"` auto-opens `MCPQRScannerSheet` when camera scanning is available; `"Pair via link or QR"` is available when editing existing servers; Bonjour discovery for `vzrmcp` defaults to `.bearerToken` before async discovery completes; deep-link re-pairing (`pendingMCPPairing`) updates matching endpoints via `MCPServerStore.server(matchingEndpoint:)` instead of duplicating servers.
- **State reset without network I/O**: `MCPWorkspaceService.clearAuthRequired(serverID:)` clears stale `.authRequired` state back to `.disconnected` on save without triggering a network request.

## Verification

- `QA/NativeUI` `HostContracts/MCPClientContractTests` — 24/24 passed (including Bearer normalization, endpoint matching, display labels, and `vzrmcp` HTTP `401` → normalized save → connected recovery).
- `QA/NativeUI` `NativeUIFlows/MCPFlows` — 5/5 passed (including `testPairRequiresBearerTokenAndAutoParsesOnSave`).
- `./scripts/validate_open_source.sh` (1,596 keys, 14 languages; 29 brand icons; repo hygiene) — passed.
- `xcodebuild build-for-testing` (`TokenAI`, generic iOS) — `** TEST BUILD SUCCEEDED **`.
- Signed export: `ONDEVICE_APPSTORE_XCODE_BUILD=27C47 ./scripts/build_appstore.sh --enable-pcc --qwen4 PUH4GMFV56` — `verify_appstore.py --source`, `verify_appstore.py --app`, `verify_foundationmodels_symbols.sh` (176 symbols, 0 missing/deprecated), and `verify_appstore.py --distribution` passed.
- App Store Connect:
  - Build ID `d9c32101-4b93-4ca0-bed4-8c160db32df5`, `processingState=VALID`, `internalBuildState=IN_BETA_TESTING`, `externalBuildState=READY_FOR_BETA_SUBMISSION`, `usesNonExemptEncryption=false`.
  - Attached to App Store version `2.6.4` (`b608574b-e75c-4ad6-93aa-cb69ca79a103`, `PREPARE_FOR_SUBMISSION`); not submitted for App Review.
  - `en-US` TestFlight "What to Test" notes attached (`betaBuildLocalizations` ID `b2c07b19-ea5d-4455-b2b2-b5ae625ba3cf`).

## Artifact

- IPA: `build/appstore/2.6.4-151/export/TokenAI.ipa` (`100,676,432` bytes)
- SHA-256: `9df32e4214fb9941c8c5e15558a3d7fd62da46621788d21be25d0f9b78acbedb`
- Source commit: `c89ef9875ab81bf57fd9bf6f7b0e0903a7bdaca0`
- Upload receipt: `upload-receipt.json`
- TestFlight notes: `testflight-notes-en-US.txt`
