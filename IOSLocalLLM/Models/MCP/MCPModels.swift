import Darwin
import Foundation

// MARK: - Protocol Versions

/// Supported Model Context Protocol revisions, ordered newest-first.
nonisolated enum MCPProtocolVersion: String, Codable, CaseIterable, Comparable, Sendable {
    case v2026_07_28 = "2026-07-28"
    case v2025_11_25 = "2025-11-25"
    case v2025_06_18 = "2025-06-18"
    case v2025_03_26 = "2025-03-26"
    case v2024_11_05 = "2024-11-05"

    static let allSupported: [MCPProtocolVersion] = [
        .v2026_07_28,
        .v2025_11_25,
        .v2025_06_18,
        .v2025_03_26,
        .v2024_11_05,
    ]

    static let latestStateless: MCPProtocolVersion = .v2026_07_28
    static let latestStateful: MCPProtocolVersion = .v2025_11_25

    var isStateless: Bool { self == .v2026_07_28 }
    var supportsHTTPBatchRemoval: Bool { self >= .v2025_06_18 }
    var supportsStreamableHTTP: Bool { self >= .v2025_03_26 }

    var displayName: String {
        switch self {
        case .v2026_07_28: "2026-07-28 (Stateless)"
        case .v2025_11_25: "2025-11-25"
        case .v2025_06_18: "2025-06-18"
        case .v2025_03_26: "2025-03-26"
        case .v2024_11_05: "2024-11-05 (Legacy SSE)"
        }
    }

    static func < (lhs: MCPProtocolVersion, rhs: MCPProtocolVersion) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

// MARK: - Dynamic JSON Value

nonisolated enum MCPJSONValue: Codable, Equatable, Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([MCPJSONValue])
    case object([String: MCPJSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let bool = try? container.decode(Bool.self) {
            self = .bool(bool)
        } else if let int = try? container.decode(Int64.self) {
            self = .int(int)
        } else if let double = try? container.decode(Double.self) {
            self = .double(double)
        } else if let string = try? container.decode(String.self) {
            self = .string(string)
        } else if let array = try? container.decode([MCPJSONValue].self) {
            self = .array(array)
        } else if let object = try? container.decode([String: MCPJSONValue].self) {
            self = .object(object)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    init?(any value: Any) {
        if value is NSNull {
            self = .null
        } else if let json = value as? MCPJSONValue {
            self = json
        } else if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
            } else {
                let typeEncoding = String(cString: number.objCType)
                if typeEncoding == "d" || typeEncoding == "f" {
                    let doubleVal = number.doubleValue
                    if doubleVal.isFinite, floor(doubleVal) == doubleVal,
                       doubleVal >= Double(Int64.min), doubleVal <= Double(Int64.max) - 1024,
                       number.description.contains(".") == false {
                        self = .int(Int64(doubleVal))
                    } else {
                        self = .double(doubleVal)
                    }
                } else {
                    self = .int(number.int64Value)
                }
            }
        } else if let bool = value as? Bool {
            self = .bool(bool)
        } else if let int = value as? Int {
            self = .int(Int64(int))
        } else if let int64 = value as? Int64 {
            self = .int(int64)
        } else if let double = value as? Double {
            self = double.isFinite ? .double(double) : .null
        } else if let string = value as? String {
            self = .string(string)
        } else if let array = value as? [Any] {
            self = .array(array.compactMap(MCPJSONValue.init(any:)))
        } else if let dict = value as? [String: Any] {
            var mapped: [String: MCPJSONValue] = [:]
            for (k, v) in dict {
                if let converted = MCPJSONValue(any: v) { mapped[k] = converted }
            }
            self = .object(mapped)
        } else {
            return nil
        }
    }

    static func object(from foundation: [String: Any]) -> [String: MCPJSONValue] {
        var result: [String: MCPJSONValue] = [:]
        for (key, value) in foundation {
            if let converted = MCPJSONValue(any: value) {
                result[key] = converted
            }
        }
        return result
    }

    func toFoundation() -> Any {
        switch self {
        case .null: return NSNull()
        case .bool(let value): return value
        case .int(let value): return value
        case .double(let value): return value
        case .string(let value): return value
        case .array(let value): return value.map { $0.toFoundation() }
        case .object(let value): return value.mapValues { $0.toFoundation() }
        }
    }

    func prettyJSON() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(self),
              let string = String(data: data, encoding: .utf8) else {
            return compactJSON()
        }
        return string
    }

    func compactJSON() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self),
              let string = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return string
    }

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    var intValue: Int64? {
        switch self {
        case .int(let value): return value
        case .double(let value) where value.isFinite && floor(value) == value
            && value >= Double(Int64.min) && value <= Double(Int64.max) - 1024:
            return Int64(value)
        default: return nil
        }
    }

    var doubleValue: Double? {
        switch self {
        case .int(let value): return Double(value)
        case .double(let value): return value
        default: return nil
        }
    }

    var arrayValue: [MCPJSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    var objectValue: [String: MCPJSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    subscript(key: String) -> MCPJSONValue? {
        if case .object(let dict) = self { return dict[key] }
        return nil
    }
}

// MARK: - JSON-RPC 2.0 Types

nonisolated enum MCPRequestID: Codable, Hashable, Sendable {
    case int(Int64)
    case string(String)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let int = try? container.decode(Int64.self) {
            self = .int(int)
        } else if let string = try? container.decode(String.self) {
            self = .string(string)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid JSON-RPC id")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .int(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        }
    }

    var stringKey: String {
        switch self {
        case .int(let value): return "i:\(value)"
        case .string(let value): return "s:\(value)"
        }
    }
}

nonisolated struct MCPJSONRPCError: Codable, Equatable, Sendable {
    static let parseError = -32700
    static let invalidRequest = -32600
    static let methodNotFound = -32601
    static let invalidParams = -32602
    static let internalError = -32603
    static let resourceNotFound = -32002
    static let unsupportedProtocolVersion = -32022
    static let urlElicitationRequired = -32042

    let code: Int
    let message: String
    let data: MCPJSONValue?

    init(code: Int, message: String, data: MCPJSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }

    var supportedVersionsFromData: [MCPProtocolVersion] {
        guard let list = data?["supported"]?.arrayValue else { return [] }
        return list.compactMap { $0.stringValue.flatMap(MCPProtocolVersion.init(rawValue:)) }
    }
}

nonisolated struct MCPJSONRPCRequest: Codable, Equatable, Sendable {
    var jsonrpc: String = "2.0"
    let id: MCPRequestID
    let method: String
    let params: MCPJSONValue?
}

nonisolated struct MCPJSONRPCNotification: Codable, Equatable, Sendable {
    var jsonrpc: String = "2.0"
    let method: String
    let params: MCPJSONValue?
}

nonisolated struct MCPJSONRPCResponse: Codable, Equatable, Sendable {
    var jsonrpc: String = "2.0"
    let id: MCPRequestID?
    let result: MCPJSONValue?
    let error: MCPJSONRPCError?
}

nonisolated enum MCPJSONRPCMessage: Equatable, Sendable {
    case request(MCPJSONRPCRequest)
    case notification(MCPJSONRPCNotification)
    case response(id: MCPRequestID?, result: MCPJSONValue)
    case error(id: MCPRequestID?, error: MCPJSONRPCError)

    static func decode(from data: Data) throws -> MCPJSONRPCMessage {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MCPError.invalidResponse
        }
        let hasMethod = object["method"] is String
        let hasID = object.keys.contains("id") && !(object["id"] is NSNull)
        let decoder = JSONDecoder()

        if hasMethod && hasID {
            return .request(try decoder.decode(MCPJSONRPCRequest.self, from: data))
        } else if hasMethod {
            return .notification(try decoder.decode(MCPJSONRPCNotification.self, from: data))
        } else if object["error"] != nil && !(object["error"] is NSNull) {
            let envelope = try decoder.decode(MCPJSONRPCResponse.self, from: data)
            guard let rpcError = envelope.error else { throw MCPError.invalidResponse }
            return .error(id: envelope.id, error: rpcError)
        } else if object.keys.contains("result") {
            let envelope = try decoder.decode(MCPJSONRPCResponse.self, from: data)
            return .response(id: envelope.id, result: envelope.result ?? .null)
        } else {
            throw MCPError.invalidResponse
        }
    }
}

// MARK: - Metadata & Capabilities

nonisolated struct MCPIcon: Codable, Equatable, Hashable, Sendable {
    let src: String
    let mimeType: String?
    let sizes: [String]?
    let theme: String?
}

nonisolated struct MCPImplementation: Codable, Equatable, Sendable {
    let name: String
    let title: String?
    let version: String
    let description: String?
    let icons: [MCPIcon]?
    let websiteUrl: String?

    init(name: String, title: String? = nil, version: String,
         description: String? = nil, icons: [MCPIcon]? = nil, websiteUrl: String? = nil) {
        self.name = name
        self.title = title
        self.version = version
        self.description = description
        self.icons = icons
        self.websiteUrl = websiteUrl
    }

    var displayName: String {
        if let title, !title.isEmpty { return title }
        return name
    }
}

nonisolated struct MCPClientCapabilities: Codable, Equatable, Sendable {
    struct Roots: Codable, Equatable, Sendable {
        var listChanged: Bool?
    }
    struct Sampling: Codable, Equatable, Sendable {
        struct Tools: Codable, Equatable, Sendable {}
        struct Context: Codable, Equatable, Sendable {}
        var tools: Tools?
        var context: Context?
    }
    struct Elicitation: Codable, Equatable, Sendable {
        struct Form: Codable, Equatable, Sendable {}
        struct URLMode: Codable, Equatable, Sendable {}
        var form: Form?
        var url: URLMode?
    }
    struct Tasks: Codable, Equatable, Sendable {
        struct List: Codable, Equatable, Sendable {}
        struct Cancel: Codable, Equatable, Sendable {}
        struct Requests: Codable, Equatable, Sendable {
            struct Elicitation: Codable, Equatable, Sendable { var create: MCPJSONValue? }
            struct Sampling: Codable, Equatable, Sendable { var createMessage: MCPJSONValue? }
            var elicitation: Elicitation?
            var sampling: Sampling?
        }
        var list: List?
        var cancel: Cancel?
        var requests: Requests?
    }

    var roots: Roots?
    var sampling: Sampling?
    var elicitation: Elicitation?
    var tasks: Tasks?
    var experimental: [String: MCPJSONValue]?

    static func forConfiguration(_ config: MCPServerConfiguration) -> MCPClientCapabilities {
        var caps = MCPClientCapabilities()
        if config.exposeRoots {
            caps.roots = Roots(listChanged: true)
        }
        if config.allowSampling {
            caps.sampling = Sampling(tools: .init(), context: .init())
        }
        if config.allowElicitation {
            caps.elicitation = Elicitation(form: .init(), url: .init())
        }
        if config.allowElicitation || config.allowSampling {
            caps.tasks = Tasks(
                list: .init(),
                cancel: .init(),
                requests: Tasks.Requests(
                    elicitation: config.allowElicitation ? .init(create: .object([:])) : nil,
                    sampling: config.allowSampling ? .init(createMessage: .object([:])) : nil
                )
            )
        }
        return caps
    }
}

nonisolated struct MCPServerCapabilities: Codable, Equatable, Sendable {
    struct Tools: Codable, Equatable, Sendable {
        var listChanged: Bool?
    }
    struct Resources: Codable, Equatable, Sendable {
        var subscribe: Bool?
        var listChanged: Bool?
    }
    struct Prompts: Codable, Equatable, Sendable {
        var listChanged: Bool?
    }
    struct Logging: Codable, Equatable, Sendable {}
    struct Completions: Codable, Equatable, Sendable {}
    struct Tasks: Codable, Equatable, Sendable {
        struct List: Codable, Equatable, Sendable {}
        struct Cancel: Codable, Equatable, Sendable {}
        struct Requests: Codable, Equatable, Sendable {
            struct Tools: Codable, Equatable, Sendable { var call: MCPJSONValue? }
            var tools: Tools?
        }
        var list: List?
        var cancel: Cancel?
        var requests: Requests?
    }

    var tools: Tools?
    var resources: Resources?
    var prompts: Prompts?
    var logging: Logging?
    var completions: Completions?
    var tasks: Tasks?
    var experimental: [String: MCPJSONValue]?

    var supportsTools: Bool { tools != nil }
    var supportsResources: Bool { resources != nil }
    var supportsResourceSubscriptions: Bool { resources?.subscribe == true }
    var supportsPrompts: Bool { prompts != nil }
    var supportsLogging: Bool { logging != nil }
    var supportsCompletions: Bool { completions != nil }
    var supportsTasks: Bool { tasks != nil }
}

nonisolated struct MCPInitializeResult: Codable, Equatable, Sendable {
    let protocolVersion: String
    let capabilities: MCPServerCapabilities
    let serverInfo: MCPImplementation
    let instructions: String?
}

nonisolated struct MCPDiscoverResult: Equatable, Sendable {
    let supportedVersions: [MCPProtocolVersion]
    let capabilities: MCPServerCapabilities
    let serverInfo: MCPImplementation?
    let instructions: String?
    let ttlMs: Int?
    let cacheScope: String?

    init(supportedVersions: [MCPProtocolVersion],
         capabilities: MCPServerCapabilities,
         serverInfo: MCPImplementation?,
         instructions: String?,
         ttlMs: Int?,
         cacheScope: String?) {
        self.supportedVersions = supportedVersions
        self.capabilities = capabilities
        self.serverInfo = serverInfo
        self.instructions = instructions
        self.ttlMs = ttlMs
        self.cacheScope = cacheScope
    }

    init(json: MCPJSONValue) throws {
        let versions = (json["supportedVersions"]?.arrayValue ?? [])
            .compactMap { $0.stringValue.flatMap(MCPProtocolVersion.init(rawValue:)) }
        guard !versions.isEmpty else { throw MCPError.invalidResponse }
        let decoder = JSONDecoder()
        let caps: MCPServerCapabilities
        if let rawCaps = json["capabilities"],
           let data = try? JSONEncoder().encode(rawCaps),
           let decoded = try? decoder.decode(MCPServerCapabilities.self, from: data) {
            caps = decoded
        } else {
            caps = MCPServerCapabilities()
        }
        var info: MCPImplementation?
        let metaInfo = json["_meta"]?["io.modelcontextprotocol/serverInfo"] ?? json["serverInfo"]
        if let rawInfo = metaInfo,
           let data = try? JSONEncoder().encode(rawInfo),
           let decoded = try? decoder.decode(MCPImplementation.self, from: data) {
            info = decoded
        }
        self.supportedVersions = versions
        self.capabilities = caps
        self.serverInfo = info
        self.instructions = json["instructions"]?.stringValue
        self.ttlMs = json["ttlMs"]?.intValue.map { Int($0) }
        self.cacheScope = json["cacheScope"]?.stringValue
    }
}

// MARK: - Server Primitives: Tools

nonisolated struct MCPToolAnnotations: Codable, Equatable, Hashable, Sendable {
    var title: String?
    var readOnlyHint: Bool?
    var destructiveHint: Bool?
    var idempotentHint: Bool?
    var openWorldHint: Bool?

    var isExplicitlyReadOnly: Bool {
        readOnlyHint == true && destructiveHint != true
    }
}

nonisolated struct MCPToolExecution: Codable, Equatable, Hashable, Sendable {
    var taskSupport: String? // "forbidden", "optional", "required"
}

nonisolated struct MCPTool: Codable, Equatable, Identifiable, Hashable, Sendable {
    var id: String { name }
    let name: String
    let title: String?
    let description: String?
    let inputSchema: MCPJSONValue
    let outputSchema: MCPJSONValue?
    let annotations: MCPToolAnnotations?
    let execution: MCPToolExecution?
    let icons: [MCPIcon]?

    init(name: String, title: String? = nil, description: String? = nil,
         inputSchema: MCPJSONValue = .object(["type": .string("object")]),
         outputSchema: MCPJSONValue? = nil,
         annotations: MCPToolAnnotations? = nil,
         execution: MCPToolExecution? = nil,
         icons: [MCPIcon]? = nil) {
        self.name = name
        self.title = title
        self.description = description
        self.inputSchema = inputSchema
        self.outputSchema = outputSchema
        self.annotations = annotations
        self.execution = execution
        self.icons = icons
    }

    var displayName: String {
        if let title, !title.isEmpty { return title }
        if let annotationTitle = annotations?.title, !annotationTitle.isEmpty { return annotationTitle }
        return name
    }
}

nonisolated struct MCPContentAnnotations: Codable, Equatable, Sendable {
    var audience: [String]?
    var priority: Double?
    var lastModified: String?
}

nonisolated enum MCPContentBlock: Codable, Equatable, Sendable {
    case text(text: String, annotations: MCPContentAnnotations? = nil)
    case image(data: String, mimeType: String, annotations: MCPContentAnnotations? = nil)
    case audio(data: String, mimeType: String, annotations: MCPContentAnnotations? = nil)
    case resourceLink(uri: String, name: String, title: String? = nil, description: String? = nil,
                      mimeType: String? = nil, size: Int64? = nil, annotations: MCPContentAnnotations? = nil)
    case resource(MCPResourceContents, annotations: MCPContentAnnotations? = nil)
    case unknown(type: String)

    private enum CodingKeys: String, CodingKey {
        case type, text, data, mimeType, uri, name, title, description, size, resource, annotations
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        let annotations = try container.decodeIfPresent(MCPContentAnnotations.self, forKey: .annotations)
        switch type {
        case "text":
            self = .text(text: try container.decode(String.self, forKey: .text), annotations: annotations)
        case "image":
            self = .image(
                data: try container.decode(String.self, forKey: .data),
                mimeType: try container.decode(String.self, forKey: .mimeType),
                annotations: annotations
            )
        case "audio":
            self = .audio(
                data: try container.decode(String.self, forKey: .data),
                mimeType: try container.decode(String.self, forKey: .mimeType),
                annotations: annotations
            )
        case "resource_link":
            self = .resourceLink(
                uri: try container.decode(String.self, forKey: .uri),
                name: try container.decodeIfPresent(String.self, forKey: .name) ?? "",
                title: try container.decodeIfPresent(String.self, forKey: .title),
                description: try container.decodeIfPresent(String.self, forKey: .description),
                mimeType: try container.decodeIfPresent(String.self, forKey: .mimeType),
                size: try container.decodeIfPresent(Int64.self, forKey: .size),
                annotations: annotations
            )
        case "resource":
            let contents = try container.decode(MCPResourceContents.self, forKey: .resource)
            self = .resource(contents, annotations: annotations)
        default:
            self = .unknown(type: type)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .text(let text, let annotations):
            try container.encode("text", forKey: .type)
            try container.encode(text, forKey: .text)
            try container.encodeIfPresent(annotations, forKey: .annotations)
        case .image(let data, let mimeType, let annotations):
            try container.encode("image", forKey: .type)
            try container.encode(data, forKey: .data)
            try container.encode(mimeType, forKey: .mimeType)
            try container.encodeIfPresent(annotations, forKey: .annotations)
        case .audio(let data, let mimeType, let annotations):
            try container.encode("audio", forKey: .type)
            try container.encode(data, forKey: .data)
            try container.encode(mimeType, forKey: .mimeType)
            try container.encodeIfPresent(annotations, forKey: .annotations)
        case .resourceLink(let uri, let name, let title, let description, let mimeType, let size, let annotations):
            try container.encode("resource_link", forKey: .type)
            try container.encode(uri, forKey: .uri)
            try container.encode(name, forKey: .name)
            try container.encodeIfPresent(title, forKey: .title)
            try container.encodeIfPresent(description, forKey: .description)
            try container.encodeIfPresent(mimeType, forKey: .mimeType)
            try container.encodeIfPresent(size, forKey: .size)
            try container.encodeIfPresent(annotations, forKey: .annotations)
        case .resource(let contents, let annotations):
            try container.encode("resource", forKey: .type)
            try container.encode(contents, forKey: .resource)
            try container.encodeIfPresent(annotations, forKey: .annotations)
        case .unknown(let type):
            try container.encode(type, forKey: .type)
        }
    }
}

nonisolated struct MCPMRTRInputRequest: Codable, Equatable, Sendable {
    let method: String
    let params: MCPJSONValue?
}

nonisolated struct MCPToolCallResult: Codable, Equatable, Sendable {
    let content: [MCPContentBlock]
    let structuredContent: MCPJSONValue?
    let isError: Bool?
    let resultType: String?
    let inputRequests: [String: MCPMRTRInputRequest]?
    let requestState: String?

    init(content: [MCPContentBlock] = [],
         structuredContent: MCPJSONValue? = nil,
         isError: Bool? = nil,
         resultType: String? = nil,
         inputRequests: [String: MCPMRTRInputRequest]? = nil,
         requestState: String? = nil) {
        self.content = content
        self.structuredContent = structuredContent
        self.isError = isError
        self.resultType = resultType
        self.inputRequests = inputRequests
        self.requestState = requestState
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        content = try container.decodeIfPresent([MCPContentBlock].self, forKey: .content) ?? []
        structuredContent = try container.decodeIfPresent(MCPJSONValue.self, forKey: .structuredContent)
        isError = try container.decodeIfPresent(Bool.self, forKey: .isError)
        resultType = try container.decodeIfPresent(String.self, forKey: .resultType)
        inputRequests = try container.decodeIfPresent([String: MCPMRTRInputRequest].self, forKey: .inputRequests)
        requestState = try container.decodeIfPresent(String.self, forKey: .requestState)
    }

    var requiresInput: Bool {
        resultType == "input_required" && (inputRequests?.isEmpty == false)
    }
}

// MARK: - Server Primitives: Resources

nonisolated struct MCPResource: Codable, Equatable, Identifiable, Hashable, Sendable {
    var id: String { uri }
    let uri: String
    let name: String
    let title: String?
    let description: String?
    let mimeType: String?
    let size: Int64?
    let icons: [MCPIcon]?

    var displayName: String {
        if let title, !title.isEmpty { return title }
        return name
    }
}

nonisolated struct MCPResourceTemplate: Codable, Equatable, Identifiable, Hashable, Sendable {
    var id: String { uriTemplate }
    let uriTemplate: String
    let name: String
    let title: String?
    let description: String?
    let mimeType: String?
    let icons: [MCPIcon]?

    var displayName: String {
        if let title, !title.isEmpty { return title }
        return name
    }
}

nonisolated struct MCPResourceContents: Codable, Equatable, Sendable {
    let uri: String
    let mimeType: String?
    let text: String?
    let blob: String?
}

nonisolated struct MCPResourceReadResult: Codable, Equatable, Sendable {
    let contents: [MCPResourceContents]
    let resultType: String?
    let inputRequests: [String: MCPMRTRInputRequest]?
    let requestState: String?

    init(contents: [MCPResourceContents] = [],
         resultType: String? = nil,
         inputRequests: [String: MCPMRTRInputRequest]? = nil,
         requestState: String? = nil) {
        self.contents = contents
        self.resultType = resultType
        self.inputRequests = inputRequests
        self.requestState = requestState
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        contents = try container.decodeIfPresent([MCPResourceContents].self, forKey: .contents) ?? []
        resultType = try container.decodeIfPresent(String.self, forKey: .resultType)
        inputRequests = try container.decodeIfPresent([String: MCPMRTRInputRequest].self, forKey: .inputRequests)
        requestState = try container.decodeIfPresent(String.self, forKey: .requestState)
    }

    var requiresInput: Bool {
        resultType == "input_required" && (inputRequests?.isEmpty == false)
    }
}

// MARK: - Server Primitives: Prompts & Completions

nonisolated struct MCPPromptArgument: Codable, Equatable, Hashable, Identifiable, Sendable {
    var id: String { name }
    let name: String
    let title: String?
    let description: String?
    let required: Bool?
}

nonisolated struct MCPPrompt: Codable, Equatable, Identifiable, Hashable, Sendable {
    var id: String { name }
    let name: String
    let title: String?
    let description: String?
    let arguments: [MCPPromptArgument]?
    let icons: [MCPIcon]?

    var displayName: String {
        if let title, !title.isEmpty { return title }
        return name
    }
}

nonisolated struct MCPPromptMessage: Codable, Equatable, Sendable {
    let role: String
    let content: MCPContentBlock
}

nonisolated struct MCPPromptGetResult: Codable, Equatable, Sendable {
    let description: String?
    let messages: [MCPPromptMessage]
    let resultType: String?
    let inputRequests: [String: MCPMRTRInputRequest]?
    let requestState: String?

    init(description: String? = nil,
         messages: [MCPPromptMessage] = [],
         resultType: String? = nil,
         inputRequests: [String: MCPMRTRInputRequest]? = nil,
         requestState: String? = nil) {
        self.description = description
        self.messages = messages
        self.resultType = resultType
        self.inputRequests = inputRequests
        self.requestState = requestState
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        messages = try container.decodeIfPresent([MCPPromptMessage].self, forKey: .messages) ?? []
        resultType = try container.decodeIfPresent(String.self, forKey: .resultType)
        inputRequests = try container.decodeIfPresent([String: MCPMRTRInputRequest].self, forKey: .inputRequests)
        requestState = try container.decodeIfPresent(String.self, forKey: .requestState)
    }

    var requiresInput: Bool {
        resultType == "input_required" && (inputRequests?.isEmpty == false)
    }
}

nonisolated enum MCPCompletionReference: Equatable, Sendable {
    case prompt(name: String)
    case resource(uri: String)

    var jsonValue: MCPJSONValue {
        switch self {
        case .prompt(let name):
            .object(["type": .string("ref/prompt"), "name": .string(name)])
        case .resource(let uri):
            .object(["type": .string("ref/resource"), "uri": .string(uri)])
        }
    }
}

nonisolated struct MCPCompletionResult: Codable, Equatable, Sendable {
    struct Completion: Codable, Equatable, Sendable {
        let values: [String]
        let total: Int?
        let hasMore: Bool?
    }
    let completion: Completion
}

// MARK: - Tasks (2025-11-25 & 2026-07-28 Extension)

nonisolated enum MCPTaskStatus: String, Codable, Sendable {
    case working
    case inputRequired = "input_required"
    case completed
    case failed
    case cancelled

    var isTerminal: Bool {
        switch self {
        case .completed, .failed, .cancelled: true
        case .working, .inputRequired: false
        }
    }
}

nonisolated struct MCPTask: Codable, Equatable, Identifiable, Sendable {
    var id: String { taskId }
    let taskId: String
    let status: MCPTaskStatus
    let statusMessage: String?
    let createdAt: String?
    let lastUpdatedAt: String?
    let ttl: Int?
    let pollInterval: Int?
}

nonisolated struct MCPCreateTaskResult: Codable, Equatable, Sendable {
    let task: MCPTask
}

// MARK: - Client Primitives: Roots, Logging, Progress

nonisolated struct MCPRoot: Codable, Equatable, Identifiable, Hashable, Sendable {
    var id: String { uri }
    let uri: String
    let name: String?
}

nonisolated enum MCPLogLevel: String, Codable, CaseIterable, Identifiable, Sendable {
    case debug, info, notice, warning, error, critical, alert, emergency
    var id: String { rawValue }
}

nonisolated struct MCPLogEntry: Equatable, Identifiable, Sendable {
    let id: UUID
    let timestamp: Date
    let level: MCPLogLevel
    let logger: String?
    let summary: String

    init(id: UUID = UUID(), timestamp: Date = .now, level: MCPLogLevel, logger: String?, summary: String) {
        self.id = id
        self.timestamp = timestamp
        self.level = level
        self.logger = logger
        self.summary = summary
    }
}

nonisolated struct MCPProgressUpdate: Equatable, Sendable {
    let progressToken: MCPRequestID
    let progress: Double
    let total: Double?
    let message: String?
}

// MARK: - Client Primitives: Elicitation (Form & URL modes)

nonisolated enum MCPElicitationMode: String, Codable, Equatable, Sendable {
    case form, url
}

nonisolated struct MCPElicitationRequest: Codable, Equatable, Sendable {
    let mode: MCPElicitationMode
    let message: String
    let requestedSchema: MCPJSONValue?
    let url: String?
    let elicitationId: String?

    init(mode: MCPElicitationMode = .form,
         message: String,
         requestedSchema: MCPJSONValue? = nil,
         url: String? = nil,
         elicitationId: String? = nil) {
        self.mode = mode
        self.message = message
        self.requestedSchema = requestedSchema
        self.url = url
        self.elicitationId = elicitationId
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mode = try container.decodeIfPresent(MCPElicitationMode.self, forKey: .mode) ?? .form
        message = try container.decode(String.self, forKey: .message)
        requestedSchema = try container.decodeIfPresent(MCPJSONValue.self, forKey: .requestedSchema)
        url = try container.decodeIfPresent(String.self, forKey: .url)
        elicitationId = try container.decodeIfPresent(String.self, forKey: .elicitationId)
    }
}

nonisolated enum MCPElicitationAction: String, Codable, Equatable, Sendable {
    case accept, decline, cancel
}

nonisolated struct MCPElicitationResponse: Codable, Equatable, Sendable {
    let action: MCPElicitationAction
    let content: [String: MCPJSONValue]?

    init(action: MCPElicitationAction, content: [String: MCPJSONValue]? = nil) {
        self.action = action
        self.content = content
    }
}

// MARK: - Client Primitives: Sampling (including SEP-1577 tools)

nonisolated enum MCPSamplingContentBlock: Codable, Equatable, Sendable {
    case text(String)
    case image(data: String, mimeType: String)
    case audio(data: String, mimeType: String)
    case toolUse(id: String, name: String, input: [String: MCPJSONValue])
    case toolResult(toolUseId: String, content: [MCPContentBlock], structuredContent: MCPJSONValue?, isError: Bool?)

    private enum CodingKeys: String, CodingKey {
        case type, text, data, mimeType, id, name, input, toolUseId, content, structuredContent, isError
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "text":
            self = .text(try container.decode(String.self, forKey: .text))
        case "image":
            self = .image(
                data: try container.decode(String.self, forKey: .data),
                mimeType: try container.decode(String.self, forKey: .mimeType)
            )
        case "audio":
            self = .audio(
                data: try container.decode(String.self, forKey: .data),
                mimeType: try container.decode(String.self, forKey: .mimeType)
            )
        case "tool_use":
            self = .toolUse(
                id: try container.decode(String.self, forKey: .id),
                name: try container.decode(String.self, forKey: .name),
                input: try container.decodeIfPresent([String: MCPJSONValue].self, forKey: .input) ?? [:]
            )
        case "tool_result":
            self = .toolResult(
                toolUseId: try container.decode(String.self, forKey: .toolUseId),
                content: try container.decodeIfPresent([MCPContentBlock].self, forKey: .content) ?? [],
                structuredContent: try container.decodeIfPresent(MCPJSONValue.self, forKey: .structuredContent),
                isError: try container.decodeIfPresent(Bool.self, forKey: .isError)
            )
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: container, debugDescription: "Unsupported sampling content type")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .text(let text):
            try container.encode("text", forKey: .type)
            try container.encode(text, forKey: .text)
        case .image(let data, let mimeType):
            try container.encode("image", forKey: .type)
            try container.encode(data, forKey: .data)
            try container.encode(mimeType, forKey: .mimeType)
        case .audio(let data, let mimeType):
            try container.encode("audio", forKey: .type)
            try container.encode(data, forKey: .data)
            try container.encode(mimeType, forKey: .mimeType)
        case .toolUse(let id, let name, let input):
            try container.encode("tool_use", forKey: .type)
            try container.encode(id, forKey: .id)
            try container.encode(name, forKey: .name)
            try container.encode(input, forKey: .input)
        case .toolResult(let toolUseId, let content, let structuredContent, let isError):
            try container.encode("tool_result", forKey: .type)
            try container.encode(toolUseId, forKey: .toolUseId)
            try container.encode(content, forKey: .content)
            try container.encodeIfPresent(structuredContent, forKey: .structuredContent)
            try container.encodeIfPresent(isError, forKey: .isError)
        }
    }

    var textSummary: String {
        switch self {
        case .text(let text): return text
        case .image(_, let mimeType): return "[Image: \(mimeType)]"
        case .audio(_, let mimeType): return "[Audio: \(mimeType)]"
        case .toolUse(_, let name, let input): return "[Tool call: \(name)(\(MCPJSONValue.object(input).compactJSON()))]"
        case .toolResult(let id, let content, _, let isError):
            let body = content.compactMap { block -> String? in
                if case .text(let text, _) = block { return text }
                return nil
            }.joined(separator: "\n")
            return "[Tool result \(id)\(isError == true ? " (error)" : ""): \(body)]"
        }
    }
}

/// Supports both a single content object and an array of content blocks (SEP-1577).
nonisolated struct MCPSamplingMessage: Codable, Equatable, Sendable {
    let role: String
    let contentBlocks: [MCPSamplingContentBlock]

    private enum CodingKeys: String, CodingKey { case role, content }

    init(role: String, contentBlocks: [MCPSamplingContentBlock]) {
        self.role = role
        self.contentBlocks = contentBlocks
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        role = try container.decode(String.self, forKey: .role)
        if let single = try? container.decode(MCPSamplingContentBlock.self, forKey: .content) {
            contentBlocks = [single]
        } else {
            contentBlocks = try container.decode([MCPSamplingContentBlock].self, forKey: .content)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(role, forKey: .role)
        if contentBlocks.count == 1, let only = contentBlocks.first {
            try container.encode(only, forKey: .content)
        } else {
            try container.encode(contentBlocks, forKey: .content)
        }
    }

    var textSummary: String {
        contentBlocks.map(\.textSummary).joined(separator: "\n")
    }
}

nonisolated struct MCPModelPreferences: Codable, Equatable, Sendable {
    struct Hint: Codable, Equatable, Sendable { var name: String? }
    var hints: [Hint]?
    var costPriority: Double?
    var speedPriority: Double?
    var intelligencePriority: Double?
}

nonisolated struct MCPSamplingToolChoice: Codable, Equatable, Sendable {
    var mode: String? // "auto", "required", "none"
}

nonisolated struct MCPSamplingRequest: Codable, Equatable, Sendable {
    let messages: [MCPSamplingMessage]
    let modelPreferences: MCPModelPreferences?
    let systemPrompt: String?
    let includeContext: String?
    let temperature: Double?
    let maxTokens: Int
    let stopSequences: [String]?
    let metadata: MCPJSONValue?
    let tools: [MCPTool]?
    let toolChoice: MCPSamplingToolChoice?
}

nonisolated struct MCPSamplingResult: Codable, Equatable, Sendable {
    let role: String
    let contentBlocks: [MCPSamplingContentBlock]
    let model: String
    let stopReason: String?

    private enum CodingKeys: String, CodingKey { case role, content, model, stopReason }

    init(role: String = "assistant",
         contentBlocks: [MCPSamplingContentBlock],
         model: String,
         stopReason: String? = "endTurn") {
        self.role = role
        self.contentBlocks = contentBlocks
        self.model = model
        self.stopReason = stopReason
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        role = try container.decode(String.self, forKey: .role)
        model = try container.decode(String.self, forKey: .model)
        stopReason = try container.decodeIfPresent(String.self, forKey: .stopReason)
        if let single = try? container.decode(MCPSamplingContentBlock.self, forKey: .content) {
            contentBlocks = [single]
        } else {
            contentBlocks = try container.decode([MCPSamplingContentBlock].self, forKey: .content)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(role, forKey: .role)
        try container.encode(model, forKey: .model)
        try container.encodeIfPresent(stopReason, forKey: .stopReason)
        if contentBlocks.count == 1, let only = contentBlocks.first {
            try container.encode(only, forKey: .content)
        } else {
            try container.encode(contentBlocks, forKey: .content)
        }
    }
}

// MARK: - Server Configuration & Policy

nonisolated enum MCPTransportPreference: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto, streamableHTTP, legacySSE
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .auto: "Automatic (Recommended)"
        case .streamableHTTP: "Streamable HTTP"
        case .legacySSE: "Legacy HTTP+SSE"
        }
    }
}

nonisolated enum MCPAuthMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case none, bearerToken, customHeaders, oauth21
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .none: "None"
        case .bearerToken: "Bearer token"
        case .customHeaders: "Custom headers"
        case .oauth21: "OAuth 2.1"
        }
    }
}

nonisolated enum MCPToolApprovalPolicy: String, Codable, CaseIterable, Identifiable, Sendable {
    case askEveryTime, autoApproveReadOnly, allowAll
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .askEveryTime: "Ask every time"
        case .autoApproveReadOnly: "Auto-allow read-only"
        case .allowAll: "Allow all tools"
        }
    }
}

/// Non-secret server metadata persisted in UserDefaults. Secrets stay in Keychain only.
nonisolated struct MCPServerConfiguration: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var endpointURL: String
    var transport: MCPTransportPreference
    var authMode: MCPAuthMode
    var isEnabled: Bool
    var approvalPolicy: MCPToolApprovalPolicy
    var disabledToolNames: Set<String>
    var autoApprovedToolNames: Set<String>
    var customHeaderNames: [String]
    var oauthClientID: String?
    var oauthClientMetadataURL: String?
    var oauthScopes: String?
    var exposeRoots: Bool
    var roots: [MCPRoot]
    var allowSampling: Bool
    var allowElicitation: Bool
    var consentFingerprint: String?

    init(id: UUID = UUID(),
         name: String = "",
         endpointURL: String = "",
         transport: MCPTransportPreference = .auto,
         authMode: MCPAuthMode = .none,
         isEnabled: Bool = true,
         approvalPolicy: MCPToolApprovalPolicy = .askEveryTime,
         disabledToolNames: Set<String> = [],
         autoApprovedToolNames: Set<String> = [],
         customHeaderNames: [String] = [],
         oauthClientID: String? = nil,
         oauthClientMetadataURL: String? = nil,
         oauthScopes: String? = nil,
         exposeRoots: Bool = false,
         roots: [MCPRoot] = [],
         allowSampling: Bool = false,
         allowElicitation: Bool = true,
         consentFingerprint: String? = nil) {
        self.id = id
        self.name = name
        self.endpointURL = endpointURL
        self.transport = transport
        self.authMode = authMode
        self.isEnabled = isEnabled
        self.approvalPolicy = approvalPolicy
        self.disabledToolNames = disabledToolNames
        self.autoApprovedToolNames = autoApprovedToolNames
        self.customHeaderNames = customHeaderNames
        self.oauthClientID = oauthClientID
        self.oauthClientMetadataURL = oauthClientMetadataURL
        self.oauthScopes = oauthScopes
        self.exposeRoots = exposeRoots
        self.roots = roots
        self.allowSampling = allowSampling
        self.allowElicitation = allowElicitation
        self.consentFingerprint = consentFingerprint
    }

    var endpointHost: String {
        URLComponents(string: endpointURL)?.host ?? "Invalid endpoint"
    }

    var privacyFingerprint: String {
        "1|\(endpointURL)|\(transport.rawValue)|\(authMode.rawValue)|\(exposeRoots)|\(allowSampling)"
    }

    var hasConsent: Bool {
        consentFingerprint == privacyFingerprint
    }

    /// Everything an open session was negotiated with. A saved change here ends that session.
    var sessionFingerprint: String {
        "\(privacyFingerprint)|\(isEnabled)|\(allowElicitation)|\(hasConsent)"
    }
}

// MARK: - WWW-Authenticate Challenge & Error Types

nonisolated struct MCPWWWAuthenticateChallenge: Equatable, Sendable {
    var resourceMetadataURL: URL?
    var scope: String?
    var error: String?
    var errorDescription: String?

    var isInsufficientScope: Bool { error == "insufficient_scope" }

    static func parse(header: String?) -> MCPWWWAuthenticateChallenge? {
        guard let header = header?.trimmingCharacters(in: .whitespacesAndNewlines),
              !header.isEmpty else { return nil }
        guard header.lowercased().contains("bearer") else { return nil }
        let pattern = #"([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(?:"([^"]*)"|([^\s,]+))"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let nsHeader = header as NSString
        var result = MCPWWWAuthenticateChallenge()
        for match in regex.matches(in: header, range: NSRange(location: 0, length: nsHeader.length)) {
            let key = nsHeader.substring(with: match.range(at: 1)).lowercased()
            let valueRange = match.range(at: 2).location != NSNotFound ? match.range(at: 2) : match.range(at: 3)
            let value = nsHeader.substring(with: valueRange)
            switch key {
            case "resource_metadata":
                if let url = URL(string: value), (try? MCPValidation.validatedExternalURL(url.absoluteString)) != nil {
                    result.resourceMetadataURL = url
                }
            case "scope": result.scope = value
            case "error": result.error = value
            case "error_description": result.errorDescription = String(value.prefix(240))
            default: break
            }
        }
        return result
    }
}

nonisolated enum MCPError: Error, LocalizedError, Equatable, Sendable {
    case disabled
    case invalidEndpoint
    case invalidName
    case invalidHeader
    case invalidURL
    case invalidRoot
    case invalidResponse
    case unsupportedProtocol([MCPProtocolVersion])
    case legacyTransportFallback
    case sessionExpired
    case authRequired(MCPWWWAuthenticateChallenge?)
    case insufficientScope(MCPWWWAuthenticateChallenge?)
    case oauthDiscoveryFailed
    case oauthRegistrationFailed
    case oauthStateMismatch
    case oauthTokenFailed
    case oauthCancelled
    case oauthUnsupportedPKCE
    case rpcError(code: Int, message: String)
    case http(Int)
    case responseTooLarge
    case notConnected
    case cancelled
    case connection
    case credentialStorage
    case consentRequired
    case capabilityUnavailable(String)
    case invalidArguments(String)
    case tooManyRoundTrips
    case taskFailed(String)

    var errorDescription: String? {
        switch self {
        case .disabled: "MCP tools are off. Enable them in Settings before connecting."
        case .invalidEndpoint: "Enter a valid HTTPS MCP server URL. HTTP is allowed only for localhost or a trusted private network."
        case .invalidName: "Enter a server name of 120 characters or fewer."
        case .invalidHeader: "Check custom header names and values. They must be single-line ASCII values."
        case .invalidURL: "The server provided an unsafe or invalid URL."
        case .invalidRoot: "Enter a valid file:// root URI without control characters."
        case .invalidResponse: "The MCP server returned an unexpected response."
        case .unsupportedProtocol: "The MCP server does not support a compatible protocol version."
        case .legacyTransportFallback: "The endpoint does not speak Streamable HTTP."
        case .sessionExpired: "The MCP session expired. Reconnect to start a new session."
        case .authRequired: "Sign in or add credentials to connect to this MCP server."
        case .insufficientScope: "Additional OAuth permissions are required for this action. Re-authorize the server."
        case .oauthDiscoveryFailed: "Could not discover OAuth metadata for this MCP server."
        case .oauthRegistrationFailed: "Could not register an OAuth client with the authorization server."
        case .oauthStateMismatch: "OAuth sign-in failed state verification. Please try again."
        case .oauthTokenFailed: "Could not obtain an OAuth access token. Check server permissions and try again."
        case .oauthCancelled: "OAuth sign-in was cancelled."
        case .oauthUnsupportedPKCE: "The authorization server does not advertise S256 PKCE support."
        case .rpcError(let code, let message): "MCP error (\(code)): \(String(message.prefix(200)))"
        case .http(let code): "MCP server request failed (HTTP \(code))."
        case .responseTooLarge: "The MCP server response exceeded the app's size limit."
        case .notConnected: "Connect to this MCP server first."
        case .cancelled: "The MCP operation was cancelled."
        case .connection: "Could not connect to the MCP server. Check the URL and network."
        case .credentialStorage: "Could not access MCP credentials in Keychain while the device is unlocked."
        case .consentRequired: "Review and allow this MCP server before connecting or using its tools."
        case .capabilityUnavailable(let cap): "This MCP server does not advertise \(cap) support."
        case .invalidArguments(let detail): "Invalid tool arguments: \(detail)"
        case .tooManyRoundTrips: "The MCP server requested too many interactive round trips."
        case .taskFailed(let message): "MCP task failed: \(String(message.prefix(200)))"
        }
    }

    static func safeMessage(_ error: Error) -> String {
        if error is CancellationError || (error as? URLError)?.code == .cancelled {
            return MCPError.cancelled.localizedDescription
        }
        return (error as? MCPError ?? .connection).localizedDescription
    }
}

// MARK: - Validation, Aliasing, URI Templates & JSON Schema

nonisolated enum MCPValidation {
    static func validatedEndpoint(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0) }),
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.fragment == nil,
              components.port.map({ (1...65_535).contains($0) }) ?? true,
              let url = components.url else {
            throw MCPError.invalidEndpoint
        }
        guard scheme == "https" || (scheme == "http" && isPrivateHost(host)) else {
            throw MCPError.invalidEndpoint
        }
        return url
    }

    static func validatedExternalURL(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              let url = components.url,
              scheme == "https" || (scheme == "http" && isPrivateHost(host)) else {
            throw MCPError.invalidURL
        }
        return url
    }

    static func validatedRootURI(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("file://"),
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let url = URL(string: trimmed),
              url.scheme?.lowercased() == "file" else {
            throw MCPError.invalidRoot
        }
        return trimmed
    }

    static func isPrivateHost(_ host: String) -> Bool {
        let cleaned = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if cleaned == "localhost" || cleaned == "::1" || cleaned.hasSuffix(".local") { return true }
        let parts = cleaned.split(separator: ".").compactMap { Int($0) }
        return parts.count == 4 && parts.allSatisfy { (0...255).contains($0) }
            && (parts[0] == 127 || parts[0] == 10
                || (parts[0] == 192 && parts[1] == 168)
                || (parts[0] == 172 && (16...31).contains(parts[1])))
    }

    static func isValidHeaderName(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= 128 else { return false }
        let forbidden: Set<String> = ["host", "content-length", "transfer-encoding", "connection"]
        guard !forbidden.contains(name.lowercased()) else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!#$%&'*+-.^_`|~")
        return name.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    static func isValidHeaderValue(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= 8_192 else { return false }
        return value.unicodeScalars.allSatisfy { $0.value >= 32 && $0.value <= 126 }
    }

    static func isSameOrigin(_ a: URL, _ b: URL) -> Bool {
        a.scheme?.lowercased() == b.scheme?.lowercased()
            && a.host?.lowercased() == b.host?.lowercased()
            && effectivePort(a) == effectivePort(b)
    }

    static func effectivePort(_ url: URL) -> Int? {
        if let port = url.port { return port }
        switch url.scheme?.lowercased() {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }

    /// Validates a server-supplied OAuth URL (discovery, authorization, token,
    /// or dynamic registration). For remote (non-private-host) MCP servers,
    /// requires `https://` and runs `URLSafetyValidator` to block SSRF to
    /// private, loopback, or link-local IP addresses.
    /// `skipDNSLookup` is intended only for mocked `URLProtocol` unit tests
    /// against non-resolvable synthetic hostnames (e.g. `*.example.com`);
    /// syntactic, scheme, private-host, and IP-literal checks still execute.
    static func validatedOAuthURL(
        _ raw: String,
        allowPrivateHost: Bool,
        skipDNSLookup: Bool = false,
        validator: URLSafetyValidator = URLSafetyValidator()
    ) async throws -> URL {
        let url = try validatedExternalURL(raw)
        if !allowPrivateHost {
            guard url.scheme?.lowercased() == "https",
                  let host = url.host, !host.isEmpty,
                  !isPrivateHost(host) else {
                throw MCPError.invalidURL
            }
            let lowerHost = host.lowercased()
            if lowerHost == "localhost"
                || lowerHost.hasSuffix(".local")
                || lowerHost.hasSuffix(".internal")
                || ["169.254.169.254", "metadata.google.internal", "metadata.aws.internal"].contains(lowerHost) {
                throw MCPError.invalidURL
            }
            let unbracketed = (lowerHost.hasPrefix("[") && lowerHost.hasSuffix("]"))
                ? String(lowerHost.dropFirst().dropLast())
                : lowerHost
            var v4 = in_addr()
            var v6 = in6_addr()
            if unbracketed.withCString({ inet_pton(AF_INET, $0, &v4) == 1 || inet_pton(AF_INET6, $0, &v6) == 1 }),
               URLSafetyValidator.isPrivateOrReserved(unbracketed) {
                throw MCPError.invalidURL
            }
            if !skipDNSLookup {
                let verdict = await validator.validate(url)
                guard verdict.isSafe else {
                    throw MCPError.invalidURL
                }
            }
        }
        return url
    }

    /// RFC 8414 §3.3 issuer validation: `metadata.issuer` must match the
    /// expected `issuerURL` (allowing only standard trailing-slash normalization
    /// on the path; rejecting different scheme, host, port, query, or fragment).
    static func issuersMatch(_ metadataIssuer: String, expected issuerURL: URL) -> Bool {
        let trimmed = metadataIssuer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let actual = URLComponents(string: trimmed),
              let expected = URLComponents(url: issuerURL, resolvingAgainstBaseURL: false),
              actual.user == nil, actual.password == nil,
              actual.query == nil, actual.fragment == nil,
              expected.user == nil, expected.password == nil,
              expected.query == nil, expected.fragment == nil,
              let actualURL = actual.url,
              let expectedURL = expected.url,
              isSameOrigin(actualURL, expectedURL) else {
            return false
        }
        func normalizedPath(_ path: String) -> String {
            path.hasSuffix("/") ? String(path.dropLast()) : path
        }
        return normalizedPath(actual.path) == normalizedPath(expected.path)
    }
}

nonisolated enum MCPToolAlias {
    static func slug(for value: String, maxLength: Int = 20) -> String {
        var out = ""
        var lastWasUnderscore = false
        for scalar in value.lowercased().unicodeScalars {
            if (scalar.value >= 97 && scalar.value <= 122) || (scalar.value >= 48 && scalar.value <= 57) {
                out.append(Character(scalar))
                lastWasUnderscore = false
            } else if !lastWasUnderscore && !out.isEmpty {
                out.append("_")
                lastWasUnderscore = true
            }
            if out.count >= maxLength { break }
        }
        while out.hasSuffix("_") { out.removeLast() }
        return out.isEmpty ? "srv" : out
    }

    static func makeAlias(serverSlug: String, toolName: String, existing: Set<String>) -> String {
        let srv = slug(for: serverSlug, maxLength: 16)
        let tool = slug(for: toolName, maxLength: 40)
        let base = "mcp_\(srv)_\(tool)"
        if !existing.contains(base) { return base }
        var counter = 2
        while existing.contains("\(base)_\(counter)") { counter += 1 }
        return "\(base)_\(counter)"
    }
}

/// RFC 6570 Level 1–2 URI template parser and expander (`{var}`, `{+var}`, `{#var}`, `{/var}`, `{?a,b}`).
nonisolated enum MCPURITemplate {
    static func variables(in template: String) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        guard let regex = try? NSRegularExpression(pattern: #"\{([+#./;?&]?)([^}]+)\}"#) else { return [] }
        let ns = template as NSString
        for match in regex.matches(in: template, range: NSRange(location: 0, length: ns.length)) {
            let expr = ns.substring(with: match.range(at: 2))
            for part in expr.split(separator: ",") {
                let name = part.trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "*"))
                    .split(separator: ":").first.map(String.init) ?? ""
                if !name.isEmpty, seen.insert(name).inserted {
                    result.append(name)
                }
            }
        }
        return result
    }

    static func expand(_ template: String, values: [String: String]) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"\{([+#./;?&]?)([^}]+)\}"#) else { return template }
        let ns = template as NSString
        let matches = regex.matches(in: template, range: NSRange(location: 0, length: ns.length))
        var output = ""
        var cursor = 0
        for match in matches {
            let whole = match.range
            if whole.location > cursor {
                output += ns.substring(with: NSRange(location: cursor, length: whole.location - cursor))
            }
            let op = ns.substring(with: match.range(at: 1))
            let vars = ns.substring(with: match.range(at: 2)).split(separator: ",").map {
                $0.trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "*"))
                    .split(separator: ":").first.map(String.init) ?? ""
            }
            let pairs: [(String, String)] = vars.compactMap { name in
                guard let value = values[name], !value.isEmpty else { return nil }
                return (name, value)
            }
            if !pairs.isEmpty {
                switch op {
                case "+":
                    output += pairs.map { encodeReserved($0.1) }.joined(separator: ",")
                case "#":
                    output += "#" + pairs.map { encodeReserved($0.1) }.joined(separator: ",")
                case "/":
                    output += "/" + pairs.map { encodeUnreserved($0.1) }.joined(separator: "/")
                case ".":
                    output += "." + pairs.map { encodeUnreserved($0.1) }.joined(separator: ".")
                case "?":
                    output += "?" + pairs.map { "\($0.0)=\(encodeUnreserved($0.1))" }.joined(separator: "&")
                case "&":
                    output += "&" + pairs.map { "\($0.0)=\(encodeUnreserved($0.1))" }.joined(separator: "&")
                default:
                    output += pairs.map { encodeUnreserved($0.1) }.joined(separator: ",")
                }
            }
            cursor = NSMaxRange(whole)
        }
        if cursor < ns.length {
            output += ns.substring(with: NSRange(location: cursor, length: ns.length - cursor))
        }
        return output
    }

    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    private static let reserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/?#[]@!$&'()*+,;=")

    private static func encodeUnreserved(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
    }

    private static func encodeReserved(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: reserved) ?? value
    }
}

nonisolated enum MCPJSONSchemaValidator {
    static func validate(_ value: MCPJSONValue, against schema: MCPJSONValue, path: String = "$") -> [String] {
        guard case .object(let rules) = schema else { return [] }
        var errors: [String] = []

        if let expectedType = rules["type"] {
            switch expectedType {
            case .string(let typeName):
                if !matchesType(value, typeName: typeName) {
                    errors.append("\(path) must be \(typeName)")
                    return errors
                }
            case .array(let typeList):
                let allowed = typeList.compactMap(\.stringValue)
                if !allowed.isEmpty && !allowed.contains(where: { matchesType(value, typeName: $0) }) {
                    errors.append("\(path) must be one of \(allowed.joined(separator: ", "))")
                    return errors
                }
            default:
                break
            }
        }

        if let constValue = rules["const"], value != constValue {
            errors.append("\(path) must equal \(constValue.compactJSON())")
        }

        if let enumValues = rules["enum"]?.arrayValue, !enumValues.contains(value) {
            errors.append("\(path) must be one of the allowed enum values")
        }

        if let anyOf = rules["anyOf"]?.arrayValue, !anyOf.isEmpty {
            if !anyOf.contains(where: { validate(value, against: $0, path: path).isEmpty }) {
                errors.append("\(path) does not match any allowed schema")
            }
        }

        if let oneOf = rules["oneOf"]?.arrayValue, !oneOf.isEmpty {
            let matchCount = oneOf.filter { validate(value, against: $0, path: path).isEmpty }.count
            if matchCount != 1 {
                errors.append("\(path) must match exactly one schema")
            }
        }

        switch value {
        case .string(let str):
            if let minLen = rules["minLength"]?.intValue, str.count < Int(minLen) {
                errors.append("\(path) length must be >= \(minLen)")
            }
            if let maxLen = rules["maxLength"]?.intValue, str.count > Int(maxLen) {
                errors.append("\(path) length must be <= \(maxLen)")
            }
        case .int, .double:
            if let num = value.doubleValue {
                if let min = rules["minimum"]?.doubleValue, num < min {
                    errors.append("\(path) must be >= \(min)")
                }
                if let max = rules["maximum"]?.doubleValue, num > max {
                    errors.append("\(path) must be <= \(max)")
                }
            }
        case .array(let items):
            if let minItems = rules["minItems"]?.intValue, items.count < Int(minItems) {
                errors.append("\(path) must contain at least \(minItems) items")
            }
            if let maxItems = rules["maxItems"]?.intValue, items.count > Int(maxItems) {
                errors.append("\(path) must contain at most \(maxItems) items")
            }
            if let itemSchema = rules["items"] {
                for (index, item) in items.enumerated() {
                    errors += validate(item, against: itemSchema, path: "\(path)[\(index)]")
                }
            }
        case .object(let dict):
            if let required = rules["required"]?.arrayValue {
                for req in required.compactMap(\.stringValue) where dict[req] == nil || dict[req]?.isNull == true {
                    errors.append("\(path).\(req) is required")
                }
            }
            let properties = rules["properties"]?.objectValue ?? [:]
            for (key, propValue) in dict {
                if let propSchema = properties[key] {
                    errors += validate(propValue, against: propSchema, path: "\(path).\(key)")
                } else if let additional = rules["additionalProperties"] {
                    if case .bool(false) = additional {
                        errors.append("\(path).\(key) is not allowed")
                    } else if case .object = additional {
                        errors += validate(propValue, against: additional, path: "\(path).\(key)")
                    }
                }
            }
        case .null, .bool:
            break
        }

        return errors
    }

    private static func matchesType(_ value: MCPJSONValue, typeName: String) -> Bool {
        switch (typeName, value) {
        case ("null", .null),
             ("boolean", .bool),
             ("string", .string),
             ("array", .array),
             ("object", .object),
             ("integer", .int),
             ("number", .int),
             ("number", .double):
            return true
        case ("integer", .double(let d)):
            return d.isFinite && floor(d) == d
        default:
            return false
        }
    }
}
