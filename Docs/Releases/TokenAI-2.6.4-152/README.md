# TokenAI 2.6.4 (152) — MCP tool visibility, full 35-tool prompt budget & GGUF prewarm refresh

App Store version `2.6.4` (`b608574b-e75c-4ad6-93aa-cb69ca79a103`, `PREPARE_FOR_SUBMISSION`) with build `152` attached and `en-US` TestFlight "What to Test" notes updated. Source commit: `87480de19342042be6b429777c1579b64a35cb6e`.

## What changed on top of 151

- **Full 35-tool prompt budget**: `MCPWorkspaceService.promptAddendum` raises `maxChars` (`2,000` compact / `7,500` full), uses compact pack rules when more than 12 tools are active, and falls back from descriptions to concise signatures (`- alias(params) [tag]`) if truncated so `vm_start`, `vm_exec`, `vm_status`, `vm_stop`, `vm_task`, `phone_*`, `mac_*`, and `web_fetch` remain visible to the model.
- **Disconnected-server prompt note**: When a server is selected for a chat but disconnected (e.g., after relaunch), `promptAddendum` emits a factual status note directing the user to tap Connect rather than letting the model claim MCP tools do not exist.
- **Visible chat MCP bar & detail toggle**: `CodingAssistantView` now displays `MCPChatIndicator` whenever MCP tools are enabled and at least one enabled server exists (`"MCP ready · … — tap to enable"`, disconnected status with one-tap `Connect`, or connected server/tool count). `MCPServerDetailView` adds a **"Use in current chat"** toggle (consent-gated) directly inside the Connection section.
- **GGUF prewarm refresh**: `CodingAssistantView` calls `assistant.refreshGGUFSystemPrewarmIfIdle()` when `mcp.activeToolNames` changes so Qwen4 / Pack of Pups / MiniCPM5 KV prefixes include MCP tools immediately once `tools/list` completes.

## Verification

- `./scripts/validate_open_source.sh` (1,596 keys, 14 languages; 29 brand icons; repo hygiene) — passed.
- `QA/NativeUI` `HostContracts/MCPClientContractTests` — 25/25 passed (including `testPromptAddendumIncludesAll35ToolsAndReportsDisconnectedSelectedServer`).
- `QA/NativeUI` `NativeUIFlows/MCPFlows` — 5/5 passed.
- Signed export: `ONDEVICE_APPSTORE_XCODE_BUILD=27C47 ./scripts/build_appstore.sh --enable-pcc --qwen4 PUH4GMFV56` — `verify_appstore.py --source`, `verify_appstore.py --app`, `verify_foundationmodels_symbols.sh` (176 symbols, 0 missing/deprecated), and `verify_appstore.py --distribution` passed.
- App Store Connect:
  - Build ID `ba93963e-b6d6-4396-b1fb-19c0b879e37d`, `processingState=VALID`, `internalBuildState=READY_FOR_BETA_TESTING`, `externalBuildState=READY_FOR_BETA_SUBMISSION`, `usesNonExemptEncryption=false`.
  - Attached to App Store version `2.6.4` (`b608574b-e75c-4ad6-93aa-cb69ca79a103`, `PREPARE_FOR_SUBMISSION`); not submitted for App Review.
  - `en-US` TestFlight "What to Test" notes attached (`betaBuildLocalizations` ID `e59656e0-e52b-42b4-9e3c-3c92262a467f`).

## Artifact

- IPA: `build/appstore/2.6.4-152/export/TokenAI.ipa` (`100,702,143` bytes)
- SHA-256: `d449b05b01b27c3e05fbd9bab47284394ac50d3e9589e084e13013de69e08523`
- Source commit: `87480de19342042be6b429777c1579b64a35cb6e`
- Upload receipt: `upload-receipt.json`
- TestFlight notes: `testflight-notes-en-US.txt`
