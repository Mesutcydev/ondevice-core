# AI and agent integration

For agents inside the app's chat, optional [GitHub repository tools](GITHUB_TOOLS.md)
and [MCP client servers](MCP_CLIENT.md) are off by default and separate from
the local API and paired Mac bridge. GitHub uses per-chat repo/branch scope,
device-only Keychain credentials, protected drafts, and native review before
publishing changes. MCP supports `2026-07-28` stateless + MRTR through
`2024-11-05` legacy HTTP+SSE with OAuth 2.1, elicitation, and approval-gated
sampling. Supported local and API chat models share the existing tool bridge;
a provider never receives repository or MCP credentials.

iOS Local LLM can act as a private local inference endpoint for development
tools and AI agents. These interfaces are opt-in and remain separate from the
app's normal on-device UI.

This document describes the implemented compatibility surface. It does not
claim complete compatibility with every option in the upstream APIs.

## Local API server

Open **API server** from the app’s leading sidebar and enable the server there. The default port is
`11434`, and the UI displays the reachable LAN address and generated API key.
The page also offers setup previews while stopped, copyable model IDs and
OpenAI/Anthropic/Ollama commands, and an expandable catalog including the
classifier routes. Start/Stop and Restart report the listener state separately
from the shared model runtime. The server model picker includes installed local
models only; cloud chat selections cannot serve this API. Revealed keys are
hidden again when leaving the workspace or backgrounding the app.
Loading from this workspace uses installed model files; a missing selection
opens Models for an explicit download.

Every request requires either:

```http
Authorization: Bearer YOUR_IOS_LOCAL_LLM_KEY
```

or:

```http
x-api-key: YOUR_IOS_LOCAL_LLM_KEY
```

The key is generated locally, stored in Keychain, and can be rotated from the
app. Traffic is plain HTTP, so use the server only on a trusted network. The
listener stops when iOS backgrounds the app.

The API server page can disable tool calling, require sequential tool calls,
validate emitted tool arguments against their supplied JSON schemas, automatically
load an already downloaded selected model when the server starts in the foreground,
ask the model to skip reasoning, and lower the API output cap. Existing
installations keep their previous behavior until these controls are changed.
Requests with tools use the same output cap as plain ones (4,096 tokens at
most), and every reply has five minutes. A reply that was cut short says so:
`finish_reason: "length"`, `stop_reason: "max_tokens"`, `done_reason: "length"`,
or a Responses `status` of `incomplete`. Closing the connection stops the model.
API inference requires a loaded on-device model; selecting Apple Private Cloud
does not route API requests to the cloud. Auto-loading uses the app's existing
memory and thermal admission checks and never downloads weights implicitly.
Text and embedded base64 images are accepted for user messages when the loaded
local model supports vision. Remote image URLs are rejected. HTTP/1.1 connections
can be reused for multiple requests, including chunked streaming responses.

### Implemented routes

| Dialect | Method and route | Notes |
| --- | --- | --- |
| Discovery | `GET /` or `GET /v1` | Authenticated route and authentication summary |
| OpenAI | `GET /v1/models` | Lists locally available assistant models |
| OpenAI | `GET /v1/models/{model}` | Returns metadata for the selected model ID or repository ID |
| OpenAI | `GET /v1/aider/config` | Exports local Aider metadata and setup commands using current device limits |
| OpenAI | `POST /v1/chat/completions` | Text/image chat, streaming, and supported tool calls |
| OpenAI | `POST /v1/responses` | Text/image input, streaming, and function tool calls; nothing is stored |
| Classifiers | `GET /v1/classifiers` | Installed encoder classifiers, supported tasks and loaded state |
| Classifiers | `POST /v1/classifiers/activate` | Explicitly activates an installed classifier through shared memory/thermal admission |
| Classifiers | `POST /v1/classifications` | Choice probabilities, expected rubric score or yes probability; requested classifier must already be active |
| Anthropic | `POST /v1/messages` | Text/image user messages and supported tool-use blocks |
| Ollama | `GET /api/tags` | Lists available models |
| Ollama | `GET /api/ps` | Lists the active model only while it is loaded |
| Ollama | `GET /api/version` | Returns the OnDevice Max app version |
| Ollama | `POST /api/show` | Returns local model information |
| Ollama | `POST /api/chat` | Text/image chat and supported tool definitions |
| Ollama | `POST /api/generate` | Prompt-based text/image generation |

Unsupported request options are rejected explicitly rather than silently
ignored. The route implementation and decoding rules live in
`IOSLocalLLM/Services/Bridge/LocalAPIServer.swift`.

### OpenAI-compatible example

```bash
export OPENAI_BASE_URL="http://IPHONE_IP:11434/v1"
export OPENAI_API_KEY="YOUR_IOS_LOCAL_LLM_KEY"

curl "$OPENAI_BASE_URL/models" \
  -H "Authorization: Bearer $OPENAI_API_KEY"

curl "$OPENAI_BASE_URL/chat/completions" \
  -H "Authorization: Bearer $OPENAI_API_KEY" \
  -H "Content-Type: application/json" \
  -d '{
    "model": "LOCAL_MODEL_ID",
    "messages": [{"role": "user", "content": "Explain this Swift error."}],
    "stream": false
  }'
```

The requested model must be installed and must match a model ID or repository
ID known to the app. Memory and thermal safety gates may refuse or shorten
work even when a request is otherwise valid.

## Classifier functions

These routes use the same bearer key and opt-in LAN server as chat. They never
download weights or route to a remote provider. Activating a classifier releases
the other heavy model; it refuses while voice, chat generation or image work
is active. The native UI's classifier form and these functions use the same
host adapter. Classifiers remain separate from `/v1/models` chat selections.
Installed portable Julia/Laya decision models use `classifier:` IDs, such as
`classifier:julia-1-q8`; raw curated IDs also resolve to that namespace. FastViT
image classification is available in the native classifier workspace and is
excluded from these text-only routes. See [the classifier audit](CLASSIFIER_APP_AUDIT_2026-10-12.md).

```bash
curl "http://IPHONE_IP:11434/v1/classifiers" \
  -H "Authorization: Bearer YOUR_IOS_LOCAL_LLM_KEY"

curl "http://IPHONE_IP:11434/v1/classifiers/activate" \
  -H "Authorization: Bearer YOUR_IOS_LOCAL_LLM_KEY" \
  -H "Content-Type: application/json" \
  -d '{"model":"coreai:zoo-laya-multilingual"}'

curl "http://IPHONE_IP:11434/v1/classifications" \
  -H "Authorization: Bearer YOUR_IOS_LOCAL_LLM_KEY" \
  -H "Content-Type: application/json" \
  -d '{"model":"coreai:zoo-laya-multilingual","input":"The support was helpful.",
       "instructions":"Classify the sentiment","type":"choice",
       "options":[{"id":"positive","description":"Positive sentiment"},
                  {"id":"negative","description":"Negative sentiment"}]}'
```

For `type: "score"`, replace `options` with an ordered `rubric` string array.
The score is the expected zero-based level index. For `type: "boolean"`, use
`falseCriterion` and `trueCriterion` strings instead of options/rubric.
`calibrated: true` requests published calibration when the model supplies it.
Unknown fields, mixed task fields, oversized input and invalid options are
rejected. Responses contain `options` with per-option probabilities, the typed
`choice`/`score`/`true_probability`, temperature, and (for Laya)
`direct_answer_probability`. The latter is advisory and executes no tools.

The server serializes remote work, cancels classifier requests on client
disconnect or server stop, and applies a 180-second request deadline. Background
cleanup drains submitted graph work and suppresses late results.

## Tool calling

The OpenAI chat and Anthropic message decoders accept supported function/tool
definitions and normalize them into the app's internal tool-call format. The
optional validation setting checks emitted arguments against common JSON Schema
constraints, including required properties, types, enums, composition, and
additional properties. The parser also accepts structured XML function calls.
Tool-choice and parallel-call behavior differ by dialect. The Responses route
accepts `function` tools, `function_call` and `function_call_output` input items;
built-in tools such as web search are rejected.

`scripts/test_local_api_server.sh` runs the server over loopback sockets on a Mac.

Treat a model's emitted tool call as untrusted input:

- validate the tool name and JSON arguments;
- preserve risk levels and approval requirements;
- do not execute shell or filesystem mutations merely because a model asks;
- return structured errors rather than fabricating successful results.

`IOSLocalLLM/Services/ToolRunner.swift` contains local output parsing.
`IOSLocalLLM/Services/Bridge/LocalAPIServer.swift` contains HTTP tool schemas and
response encoding.

## Paired Mac agent channel

The Mac bridge is a separate, pairing-authenticated channel for grounding an
iPhone assistant in the paired Mac's current context.

The wire protocol uses versioned JSON envelopes for:

- `tool_call`
- `tool_result`
- `tools_list`
- `heartbeat`
- protocol-level `error`

Risk levels are:

- `SAFE_READ`
- `LOW_RISK_ACTION`
- `MEDIUM_RISK_ACTION`
- `HIGH_RISK_ACTION`

The current iPhone flow focuses on safe read-only context, such as the
frontmost app, window title, selected text, and workspace path. A user can
request that context per message with `/mac`; the app does not continuously
observe the Mac.

The canonical iOS protocol types are in
`IOSLocalLLM/Services/Bridge/Agent/AgentProtocol.swift`. Changes must remain
compatible with the matching LocalCoderBridge implementation.

## Privacy and security boundaries

- All agent/local API features are disabled until the user enables or pairs
  them.
- The local API uses a distinct bearer key from Mac pairing.
- The paired agent channel pins identities and uses its own credentials.
- Prompt content, tool arguments, selected text, and model output must not be
  written to ordinary logs.
- Network compatibility does not imply cloud inference. Generation remains
  local unless a separately identified feature explicitly says otherwise.
- Do not expose the local HTTP listener to an untrusted Wi-Fi network or the
  public internet.

## Guidance for integrations

An external agent should:

1. Query `/v1/models` before selecting a model.
2. Expect model availability to change as users download, unload, or delete
   models.
3. Handle `401`, `404`, validation failures, memory refusals, cancellation,
   and thermal throttling.
4. Prefer streaming for long responses and tolerate an early terminal event.
5. Avoid retry loops that could worsen memory or thermal pressure.
6. Keep user approval outside the model for any consequential tool action.
