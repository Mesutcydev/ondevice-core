# MCP Client

Token AI includes a zero-dependency Swift **Model Context Protocol (MCP)** client supporting the full specification lineage from `2026-07-28` back through `2024-11-05`.

MCP tools are **off by default**. Enable them in **Settings → Models & AI → API settings → MCP servers**.

## Supported protocol versions

| Version | Mode | Notes |
| --- | --- | --- |
| `2026-07-28` | Stateless (Streamable HTTP) | `server/discover` with TTL caching, per-request `_meta` negotiation, `Mcp-Method`/`Mcp-Name` routing headers, and Multi Round-Trip Requests (`resultType: "input_required"` / `requestState` / `inputResponses`) |
| `2025-11-25` | Stateful (Streamable HTTP) | `initialize` + `notifications/initialized`, `Mcp-Session-Id`, `Last-Event-ID` resumption, icons, URL-mode elicitation, OIDC discovery, CIMD, sampling with tools (SEP-1577), and experimental Tasks |
| `2025-06-18` | Stateful (Streamable HTTP) | Structured tool output + `outputSchema`, resource links, form-mode elicitation, RFC 9728 protected resource metadata, RFC 8707 resource indicators |
| `2025-03-26` | Stateful (Streamable HTTP) | Tool annotations, OAuth 2.1, Streamable HTTP POST/GET/DELETE |
| `2024-11-05` | Legacy HTTP+SSE fallback | `GET` SSE `event: endpoint` discovery + `POST` messages correlated over SSE |

## Transports

- **Streamable HTTP** (`MCPStreamableHTTPTransport`): default for `Automatic` mode. Probes `server/discover` first, falls back to stateful `initialize`, and optionally opens a background `GET` SSE channel for server-initiated notifications and requests.
- **Legacy HTTP+SSE** (`MCPLegacySSETransport`): used explicitly when selected or automatically when Streamable HTTP returns HTTP 400/404/405 without a JSON-RPC envelope.
- **Local `stdio` subprocesses**: intentionally unavailable on iOS and sandboxed Mac Catalyst. The `MCPTransport` protocol allows adding a paired Mac bridge proxy transport later.

## Security and privacy model

- **Default-off & per-chat scope**: `mcp.tools.enabled.v1` defaults to `false`. Selected server IDs belong to each conversation; restoring a conversation makes zero network requests.
- **Endpoint validation**: requires `https://`. Plain `http://` is allowed only for `localhost`, `::1`, `.local`, and RFC 1918 private networks. Embedded credentials and URL fragments are rejected.
- **Redirect protection**: ephemeral `URLSession` (no URL cache, no cookies) rejects HTTP redirects so credentials never cross origins.
- **Device-only Keychain**: bearer tokens, secret custom header values, and OAuth bundles live exclusively under `com.token.TokenAI.mcp` with `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` and are cleared by **Wipe app data**.
- **Approval policy**: defaults to **Ask every time** per server. Users can opt a server into **Auto-allow read-only** (only when `readOnlyHint == true && destructiveHint != true`), **Allow all**, or per-tool allowlists.
- **Untrusted data framing**: tool outputs, resource contents, and server instructions are wrapped in `MCP SERVER DATA START` / `END`, redacted with `RepositorySecretScanner`, and capped at 64 KiB.
- **Sampling & Elicitation**: `sampling/createMessage` always requires explicit user approval and runs through the app's existing assistant runtime (preserving memory, thermal, and residency policies). Form elicitation validates inputs against `requestedSchema`; URL elicitation discloses the target domain before opening Safari.
- **Network transparency**: every MCP and OAuth request is tracked in `NetworkActivityMonitor.shared` under static `"MCP"` and `"MCP Auth"` labels without logging prompts, arguments, outputs, or credentials.

## OAuth 2.1 flow

`MCPOAuthManager` implements:

1. `WWW-Authenticate` Bearer challenge parsing (`401` and `403 insufficient_scope`).
2. RFC 9728 Protected Resource Metadata discovery with RFC 8707 `resource` verification.
3. RFC 8414 and OpenID Connect Discovery 1.0 authorization server metadata discovery (enforcing `S256` PKCE when advertised).
4. Client resolution: pre-registered client ID → Client ID Metadata Document (CIMD) → RFC 7591 Dynamic Client Registration (DCR).
5. `ASWebAuthenticationSession` with callback `tokenai://mcp-oauth/callback`, constant-time `state` verification, token exchange with `resource`, and automatic single-retry refresh token rotation.

## LocalMCPKit v1.0.0 integration (`Packages/LocalMCPKit`)

Token AI vendors the zero-dependency `LocalMCPKit` Swift 6 package under `Packages/LocalMCPKit/` (verbatim MIT) to support local hubs such as **`vzrmcp`** alongside the full-spec MCP client:

- **Bonjour discovery (`_mcp._tcp`)**: `MCPNearbyDiscoverySection` uses `MCPBonjourDiscovery` while the **Add MCP server** sheet is open (`onAppear` / `onDisappear`, never at launch). Tapping a discovered hub pre-fills its name/URL and probes `GET /api/v1/discovery`.
- **QR & deep-link pairing**: accepts QR JSON (`{"type":"vzrmcp_mcp",...}`), `vzrmcp://pair?...`, `mcp://pair?...`, and plain HTTP(S) URLs via `LocalMCPKitBridge.parsePairing`, enforced through `MCPValidation.validatedEndpoint`. Opening a deep link or scanning a QR code always opens `MCPServerEditorView` for explicit review — it never auto-saves or auto-connects.
- **Policy Firewall approvals**: `LocalMCPKitBridge.extractPendingApproval(from:)` detects `require_approval` verdicts in `structuredContent` or text JSON fallback, records tickets on `MCPServerState.pendingApprovals` and `lastRetryableApproval` (in-memory only), and instructs the model not to claim completion. `MCPPendingApprovalsSection` polls `GET /api/v1/approvals` on connected hubs and hides cleanly on HTTP 404. Both the server inspector and `MCPApprovalRetryBanner` offer one-tap retry with `approval_ticket_id` once approved on the Mac.
- **Collision isolation**: `import LocalMCPKit` is isolated to `LocalMCPKitBridge.swift` and `LocalMCPPairingViews.swift` so types shared with `IOSLocalLLM/Models/MCP/MCPModels.swift` never collide.

## Audited MCP / `vzrmcp` capability packs

| Pack | Tools | Companion REST routes | Token AI integration |
| --- | --- | --- | --- |
| `linux_vm` (Linux Sandbox VM & headless Chromium) | `vm_status`, `vm_start`, `vm_stop`, `vm_exec`, `vm_read_file`, `vm_write_file`, `vm_list_files`, `vm_task`, `browser_open`, `browser_read`, `browser_click`, `browser_type`, `browser_scroll`, `browser_eval`, `browser_back`, `browser_reload` | `GET /api/v1/vm`, `GET /api/v1/vm/screen?w=480&format=jpeg` & `?w=1280&format=png` (ETag/304), `POST /api/v1/vm/control`, `POST /api/v1/vm/input` | Pack-aware prompt rules, structured `MCPLinuxVMCard` inline transcript cards, server inspector Start/Stop/Status section, live `MCPLinuxVMStageCard` above composer, full-screen `MCPLinuxVMZoomSheet` with pinch-zoom and explicit 2-minute confirmed browser control |
| `model_vm` (Mac Linux Model VMs) | `model_vm_status`, `model_vm_list`, `model_vm_start`, `model_vm_stop` | `GET /api/v1/models` (`openai_base_url` on `:7755/v1`) | Server inspector list with download progress/specs/Start/Stop, explicit **Add as API provider** into `APIProviderStore` (`APIProviderKind.linuxVM`, consent remains required before chatting) |
| `phone` (Phone Bridge & Recipes) | `phone_list_devices`, `phone_select_transport`, `phone_observe`, `phone_act`, `phone_task`, `phone_recipe_list`, `phone_recipe_save`, `phone_recipe_run`, `phone_recipe_delete`, `phone_approve`, `phone_policy_status` | `GET /api/v1/frame.jpg` (ETag/304, HTTP `423` secure-screen wipe, `X-Vzrmcp-Device`, `X-Vzrmcp-Overlay`, `X-Vzrmcp-Redactions`), `GET /api/v1/approvals` | Pack-aware prompt rules, live phone preview with normalized tap/box/swipe overlays and redaction boxes, immediate pixel wipe on HTTP `423`, Policy Firewall ticket retry |
| `mac_workspace` (Mac Workspace & Shortcuts) | `mac_list_files`, `mac_read_file`, `mac_search_files`, `mac_write_file`, `mac_clipboard_read`, `mac_clipboard_write`, `mac_run_shortcut`, `mac_notify` | `GET /api/v1/approvals` | Pack-aware prompt rules, high-impact approval sheet notices, Policy Firewall approval ticket handling for `mac_write_file` and `mac_run_shortcut` |
| `web` (Web Research) | `web_search`, `web_fetch` | — | Pack-aware prompt rules treating fetched content as untrusted external data with URL citations |

### Companion security & privacy invariants

- **Scene-phase privacy masking**: `MCPLinuxVMStageCard` and `MCPLinuxVMZoomSheet` hide preview pixels behind a lock placeholder whenever `scenePhase != .active`, and `MCPBridgeStageController.setBackgrounded(true)` pauses all polling and immediately disarms browser control tokens.
- **Secure-screen wipe (HTTP `423`)**: Receiving `423` from `/api/v1/frame.jpg` clears `phoneFrameData`, overlays, redactions, and cached ETag immediately.
- **Confirmed, time-boxed VM control**: `POST /api/v1/vm/control` is called only after explicit confirmation in `MCPLinuxVMZoomSheet`. Tokens stay strictly in memory, display a live countdown, warn never to enter passwords or payment details, and disarm automatically on expiry, dismiss, backgrounding, HTTP `401`/`403`, or server token error.
- **Bounded image OCR**: `MCPImageProcessor` decodes up to 2 tool result image blocks (≤ 8 MB decoded), creates a JPEG thumbnail (≤ 520px, ≤ 48 KB), runs on-device Apple Vision OCR off the main actor, redacts matches via `RepositorySecretScanner`, and caps OCR text at 2,000 characters.
- **Explicit API provider consent**: Registering a Mac `model_vm` endpoint as `APIProviderKind.linuxVM` always clears `consentFingerprint` so `APIProviderConsentView` must be reviewed before sending chat content.

## Architecture

| File | Responsibility |
| --- | --- |
| `Packages/LocalMCPKit/` | Vendored `LocalMCPKit` v1.0.0 (`MCPBonjourDiscovery`, `MCPPairingPayload`, `LocalMCPClient`, approval/discovery models) |
| `IOSLocalLLM/Models/MCP/MCPModels.swift` | Protocol versions, `MCPJSONValue`, JSON-RPC 2.0, capabilities, primitives, config, validation, aliasing, RFC 6570 URI templates, JSON Schema validator |
| `IOSLocalLLM/Models/MCP/MCPCapabilityModels.swift` | `MCPCapabilityPack`, friendly titles/rules, `MCPLinuxVMHostStatus`, `MCPLinuxModelVMStatus`, `MCPLinuxVMCard`, `MCPBridgeOverlay`, `MCPBridgeRedaction`, `MCPApprovalRetryContext` |
| `IOSLocalLLM/Services/MCP/MCPCredentialStore.swift` | Device-only Keychain storage and `MCPServerStore` |
| `IOSLocalLLM/Services/MCP/MCPOAuthManager.swift` | OAuth 2.1 discovery, DCR/CIMD, PKCE S256, `ASWebAuthenticationSession`, refresh |
| `IOSLocalLLM/Services/MCP/MCPTransport.swift` | SSE parser, Streamable HTTP transport, Legacy HTTP+SSE transport |
| `IOSLocalLLM/Services/MCP/MCPClientSession.swift` | Dual-era handshake/discovery, MRTR loop, task polling, pagination, cancellation, notifications |
| `IOSLocalLLM/Services/MCP/LocalMCPKitBridge.swift` | `LocalMCPKit` boundary bridge (pairing validation, `/api/v1/discovery`, `/api/v1/approvals`, Policy Firewall ticket extraction) |
| `IOSLocalLLM/Services/MCP/MCPCompanionBridge.swift` | `MCPCompanionURL`, ephemeral non-redirecting `MCPCompanionClient`, `MCPImageProcessor`, `MCPBridgeStageController` |
| `IOSLocalLLM/Services/MCP/MCPWorkspaceService.swift` | Multi-server coordinator, pack detection, prompt rules, tool alias binding, approval gating, model VM provider registration, secret redaction, UI prompt coordination |
| `IOSLocalLLM/Views/MCP/` | Native SwiftUI settings, server inspector (incl. Linux VM & Model VM sections), Bonjour/QR pairing, Policy Firewall approvals & retry banner, live VM/phone stage card, zoom/control sheet, structured VM cards, chat picker, approval, elicitation, and sampling sheets |
