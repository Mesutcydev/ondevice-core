import Network
import XCTest
@testable import IOSLocalLLM

/// Drives the real server over loopback sockets.
final class LocalAPISocketTests: XCTestCase {
    private typealias Script = CodingAssistantService.Script
    private static let port: UInt16 = 18_434
    private var server: LocalAPIServer!

    override func setUp() async throws {
        continueAfterFailure = false
        server = LocalAPIServer()
        let ready = expectation(description: "listening")
        await server.setEventHandler { if case .ready = $0 { ready.fulfill() } }
        try await server.start(port: Self.port)
        await fulfillment(of: [ready], timeout: 5)
    }

    // Every test reuses the port, so this also checks that stop() frees it.
    override func tearDown() async throws { await server.stop() }

    // MARK: - Helpers

    private static let toolCall = #"{"tool_calls":[{"name":"write","arguments":{"path":"a.txt"}}]}"#
    private static let chatTools: [[String: Any]] = [["type": "function", "function": ["name": "write"]]]
    private static let responseTools: [[String: Any]] = [["type": "function", "name": "write"]]
    private static let hello: [[String: Any]] = [["role": "user", "content": "Hi"]]

    private func model(_ script: Script) async {
        await MainActor.run { CodingAssistantService.shared.reset(script) }
    }

    private func send(_ path: String, _ body: [String: Any]) async throws -> (text: String, json: [String: Any]) {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(Self.port)\(path)")!)
        request.httpMethod = "POST"
        request.setValue("Bearer test-key", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body.merging(["model": "test-model"]) { $1 })
        // The gate is released just after a reply, so allow a short "busy".
        for _ in 0..<50 {
            let (data, response) = try await URLSession.shared.data(for: request)
            if (response as? HTTPURLResponse)?.statusCode == 503 {
                try await Task.sleep(for: .milliseconds(20))
                continue
            }
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            return (String(decoding: data, as: UTF8.self), json)
        }
        throw URLError(.timedOut)
    }

    /// The JSON payloads of an SSE or NDJSON reply, in order.
    private func events(_ text: String) -> [[String: Any]] {
        text.split(separator: "\n").compactMap { line in
            let payload = line.hasPrefix("data: ") ? line.dropFirst(6) : line
            return (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any]
        }
    }

    private func choice(_ json: [String: Any]) -> [String: Any] {
        (json["choices"] as? [[String: Any]])?.first ?? [:]
    }

    // MARK: - Why a reply ended

    func testCompleteAndCutRepliesReportTheirReasonInEveryDialect() async throws {
        for cut in [false, true] {
            let script = Script(hitTokenLimit: cut)
            let messages: [String: Any] = ["messages": Self.hello, "max_tokens": 50]

            await model(script)
            let chat = try await send("/v1/chat/completions", messages).json
            XCTAssertEqual(choice(chat)["finish_reason"] as? String, cut ? "length" : "stop")
            XCTAssertEqual((chat["usage"] as? [String: Any])?["prompt_tokens"] as? Int, 12)

            let chatStream = events(try await send("/v1/chat/completions",
                                                   messages.merging(["stream": true]) { $1 }).text)
            XCTAssertEqual((choice(chatStream[0])["delta"] as? [String: Any])?["role"] as? String, "assistant")
            XCTAssertEqual(chatStream.compactMap { (choice($0)["delta"] as? [String: Any])?["content"] as? String }.joined(),
                           "Hello there")
            XCTAssertEqual(choice(chatStream.last!)["finish_reason"] as? String, cut ? "length" : "stop")

            let anthropic = try await send("/v1/messages", messages).json
            XCTAssertEqual(anthropic["stop_reason"] as? String, cut ? "max_tokens" : "end_turn")

            let anthropicStream = events(try await send("/v1/messages", messages.merging(["stream": true]) { $1 }).text)
            XCTAssertEqual(anthropicStream.map { $0["type"] as? String }, [
                "message_start", "content_block_start", "content_block_delta", "content_block_delta",
                "content_block_stop", "message_delta", "message_stop"
            ])
            let delta = anthropicStream[5]
            XCTAssertEqual((delta["delta"] as? [String: Any])?["stop_reason"] as? String, cut ? "max_tokens" : "end_turn")
            XCTAssertEqual((delta["usage"] as? [String: Any])?["output_tokens"] as? Int, 2)

            let ollama = events(try await send("/api/chat", ["messages": Self.hello]).text)
            XCTAssertEqual(ollama.last?["done_reason"] as? String, cut ? "length" : "stop")
            XCTAssertEqual(ollama.last?["eval_count"] as? Int, 2)
            let generate = try await send("/api/generate", ["prompt": "Hi", "stream": false]).json
            XCTAssertEqual(generate["done_reason"] as? String, cut ? "length" : "stop")
            XCTAssertEqual(generate["response"] as? String, "Hello there")

            let response = try await send("/v1/responses", ["input": "Hi"]).json
            XCTAssertEqual(response["status"] as? String, cut ? "incomplete" : "completed")
            XCTAssertEqual((response["incomplete_details"] as? [String: Any])?["reason"] as? String,
                           cut ? "max_output_tokens" : nil)
            XCTAssertEqual(response["output_text"] as? String, "Hello there")
        }
    }

    func testResponsesStreamAnnouncesItsItems() async throws {
        await model(Script())
        let stream = events(try await send("/v1/responses", ["input": "Hi", "stream": true, "store": false]).text)
        XCTAssertEqual(stream.map { $0["type"] as? String }, [
            "response.created", "response.output_item.added", "response.content_part.added",
            "response.output_text.delta", "response.output_text.delta",
            "response.output_text.done", "response.content_part.done", "response.output_item.done",
            "response.completed"
        ])
        XCTAssertEqual(stream.map { $0["sequence_number"] as? Int }, Array(0..<9))
        let final = try XCTUnwrap(stream.last?["response"] as? [String: Any])
        XCTAssertEqual(final["output_text"] as? String, "Hello there")
        XCTAssertEqual((final["output"] as? [[String: Any]])?.first?["id"] as? String,
                       stream[3]["item_id"] as? String)
    }

    // MARK: - Tools

    func testRequestsWithToolsKeepTheirTokenBudget() async throws {
        await model(Script())
        _ = try await send("/v1/chat/completions",
                           ["messages": Self.hello, "tools": Self.chatTools, "max_tokens": 3_000])
        let requested = await MainActor.run { CodingAssistantService.shared.requestedMaxTokens }
        XCTAssertEqual(requested, 3_000)
    }

    func testToolCallsInEveryDialect() async throws {
        // Hangs after the call: the server must stop the model by itself.
        let script = Script(tokens: [String(Self.toolCall.prefix(20)), String(Self.toolCall.dropFirst(20))], hangs: true)
        for stream in [false, true] {
            await model(script)
            let chat = try await send("/v1/chat/completions",
                                      ["messages": Self.hello, "tools": Self.chatTools, "stream": stream])
            let chatEvents = stream ? events(chat.text) : [chat.json]
            XCTAssertEqual(choice(chatEvents.last!)["finish_reason"] as? String, "tool_calls")
            let holder = choice(chatEvents[0])[stream ? "delta" : "message"] as? [String: Any]
            let function = (holder?["tool_calls"] as? [[String: Any]])?.first?["function"] as? [String: Any]
            XCTAssertEqual(function?["arguments"] as? String, #"{"path":"a.txt"}"#)

            await model(script)
            let anthropic = try await send("/v1/messages", [
                "messages": Self.hello, "max_tokens": 50, "tools": [["name": "write"]], "stream": stream
            ])
            if stream {
                let delta = try XCTUnwrap(events(anthropic.text).first { $0["type"] as? String == "message_delta" })
                XCTAssertEqual((delta["delta"] as? [String: Any])?["stop_reason"] as? String, "tool_use")
                let usage = delta["usage"] as? [String: Any]
                XCTAssertEqual(usage?["output_tokens"] as? Int, 2)
                XCTAssertEqual(usage?["input_tokens"] as? Int, 11)
            } else {
                XCTAssertEqual(anthropic.json["stop_reason"] as? String, "tool_use")
            }

            await model(script)
            let ollama = try await send("/api/chat",
                                        ["messages": Self.hello, "tools": Self.chatTools, "stream": stream])
            let message = events(ollama.text).last?["message"] as? [String: Any]
            XCTAssertEqual((message?["tool_calls"] as? [[String: Any]])?.count, 1)
        }
    }

    func testResponsesToolCallsAndTheirResults() async throws {
        let script = Script(tokens: [Self.toolCall], hangs: true)
        let body: [String: Any] = ["input": "Hi", "tools": Self.responseTools,
                                   "tool_choice": ["type": "function", "name": "write"]]
        await model(script)
        let reply = try await send("/v1/responses", body).json
        let item = try XCTUnwrap((reply["output"] as? [[String: Any]])?.first)
        XCTAssertEqual(item["type"] as? String, "function_call")
        XCTAssertEqual(item["name"] as? String, "write")
        XCTAssertEqual(item["arguments"] as? String, #"{"path":"a.txt"}"#)

        await model(script)
        let stream = events(try await send("/v1/responses", body.merging(["stream": true]) { $1 }).text)
        XCTAssertEqual(stream.map { $0["type"] as? String }, [
            "response.created", "response.output_item.added", "response.function_call_arguments.delta",
            "response.function_call_arguments.done", "response.output_item.done", "response.completed"
        ])

        await model(Script())
        let answer = try await send("/v1/responses", ["tools": Self.responseTools, "input": [
            ["role": "user", "content": "Hi"], item,
            ["type": "function_call_output", "call_id": item["call_id"]!, "output": "saved"]
        ]]).json
        XCTAssertEqual(answer["output_text"] as? String, "Hello there")
        let messages = await MainActor.run { CodingAssistantService.shared.receivedMessages }
        XCTAssertEqual(messages.map(\.role), [.user, .assistant, .user])
        XCTAssertTrue(messages[1].content.contains("name=write"))
        XCTAssertTrue(messages[2].content.contains("saved"))
    }

    func testProseWithToolsStreamsAsTextAndReportsUsage() async throws {
        await model(Script(tokens: ["Sure", ", done."], hitTokenLimit: true))
        let stream = events(try await send("/v1/messages", [
            "messages": Self.hello, "max_tokens": 50, "tools": [["name": "write"]], "stream": true
        ]).text)
        XCTAssertEqual(stream.filter { $0["type"] as? String == "content_block_delta" }.count, 2)
        let delta = try XCTUnwrap(stream.first { $0["type"] as? String == "message_delta" })
        XCTAssertEqual((delta["delta"] as? [String: Any])?["stop_reason"] as? String, "max_tokens")
        XCTAssertEqual((delta["usage"] as? [String: Any])?["output_tokens"] as? Int, 2)
    }

    func testModelFailureIsAnError() async throws {
        await model(Script(tokens: ["a"], failure: "Out of memory"))
        let plain = try await send("/v1/chat/completions", ["messages": Self.hello])
        XCTAssertEqual((plain.json["error"] as? [String: Any])?["message"] as? String, "Out of memory")
        let stream = try await send("/v1/chat/completions", ["messages": Self.hello, "stream": true])
        XCTAssertNotNil(events(stream.text).last?["error"])
    }

    // MARK: - Connections

    func testHangingUpStopsAReplyThatIsNotStreamed() async throws {
        await model(Script(hangs: true))
        let connection = try await openRequest("Hi")
        try await waitUntil { !CodingAssistantService.shared.receivedMessages.isEmpty }
        connection.cancel()
        try await waitUntil { CodingAssistantService.shared.stopCount > 0 }

        // The model is free again for the next client.
        await model(Script())
        let next = try await send("/v1/chat/completions", ["messages": Self.hello]).json
        XCTAssertEqual(choice(next)["finish_reason"] as? String, "stop")
    }

    func testAKeptConnectionServesPipelinedRequests() async throws {
        await model(Script())
        let connection = try await openRequest("one", "two", "three")
        defer { connection.cancel() }
        var received = Data()
        let deadline = Date().addingTimeInterval(10)
        while received.ranges(of: Data("chat.completion".utf8)).count < 3, Date() < deadline {
            received.append(try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, error in
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume(returning: data ?? Data()) }
                }
            })
        }
        XCTAssertEqual(received.ranges(of: Data("chat.completion".utf8)).count, 3)
        let last = await MainActor.run { CodingAssistantService.shared.receivedMessages.last?.content }
        XCTAssertEqual(last, "three")
    }

    /// Opens one socket and sends each prompt as a request, slightly apart so
    /// the later ones arrive while the model is working on an earlier one.
    private func openRequest(_ prompts: String...) async throws -> NWConnection {
        let connection = NWConnection(host: "127.0.0.1", port: .init(rawValue: Self.port)!, using: .tcp)
        connection.start(queue: .global())
        for prompt in prompts {
            let body = try JSONSerialization.data(withJSONObject: [
                "model": "test-model", "messages": [["role": "user", "content": prompt]]
            ])
            let head = "POST /v1/chat/completions HTTP/1.1\r\nAuthorization: Bearer test-key\r\n"
                + "Content-Type: application/json\r\nContent-Length: \(body.count)\r\n\r\n"
            connection.send(content: Data(head.utf8) + body, completion: .idempotent)
            try await Task.sleep(for: .milliseconds(3))
        }
        return connection
    }

    private func waitUntil(_ condition: @MainActor () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<400 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Condition was not met in time", line: line)
    }
}
