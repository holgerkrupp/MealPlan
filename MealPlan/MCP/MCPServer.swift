#if os(macOS)
import Foundation
import Network
import Security

/// Local, opt-in MCP transport. Domain tools are registered by the MCP domain
/// layer; this type deliberately owns only protocol framing and authorization.
@MainActor
final class MCPServer {
    static let shared = MCPServer()

    static let endpointPath = "/mcp"
    fileprivate static let keychainAccount = "mcp-loopback-bearer"
    fileprivate static let service = Bundle.main.bundleIdentifier ?? "de.holgerkrupp.mealplan"
    private static let maxBodyBytes = 256 * 1024
    private static let maxHeaderBytes = 16 * 1024

    private var listener: NWListener?
    private var readOnlyDataSource: (any MCPReadOnlyDataSource)?
    private var authorizationProvider: (any MCPReadAuthorizationProvider)?
    private(set) var port: UInt16?
    private(set) var isRunning = false
    private(set) var credentialGeneration = 0

    private init() {}

    /// Installs the app-owned household/session projection used by MCP.
    /// The server never discovers or selects a household itself. Passing nil
    /// disables all domain tools and is the fail-closed default.
    func configureReadOnlyTools(
        dataSource: any MCPReadOnlyDataSource,
        authorizationProvider: any MCPReadAuthorizationProvider
    ) {
        self.readOnlyDataSource = dataSource
        self.authorizationProvider = authorizationProvider
    }

    func clearReadOnlyTools() {
        readOnlyDataSource = nil
        authorizationProvider = nil
    }

    var hasCredential: Bool { KeychainCredential.load() != nil }

    func start() throws {
        guard !isRunning else { return }
        guard KeychainCredential.load() != nil else { throw MCPServerError.notAuthorized }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: NWEndpoint.Host("127.0.0.1"), port: NWEndpoint.Port(rawValue: 0)!)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .global(qos: .userInitiated))
            Task { @MainActor [weak self, connection] in
                await self?.receive(connection)
            }
        }
        listener.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self else { return }
                if case .ready = state { self.port = listener.port?.rawValue; self.isRunning = true }
                if case .failed = state { self.stop() }
            }
        }
        listener.start(queue: .global(qos: .userInitiated))
        self.listener = listener
    }

    func stop() {
        listener?.cancel()
        listener = nil
        port = nil
        isRunning = false
    }

    func enable() throws {
        guard KeychainCredential.load() == nil else { try start(); return }
        try KeychainCredential.save(Data(Self.randomToken.utf8))
        credentialGeneration += 1
        try start()
    }

    func revoke() {
        stop()
        KeychainCredential.delete()
        credentialGeneration += 1
    }

    private func receive(_ connection: NWConnection) async {
        do {
            let request = try await readRequest(connection)
            let response = await handle(request)
            connection.send(content: response.data, completion: .contentProcessed { _ in connection.cancel() })
        } catch {
            connection.send(content: HTTPResponse.badRequest.data, completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    private func readRequest(_ connection: NWConnection) async throws -> HTTPRequest {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: Self.maxHeaderBytes + Self.maxBodyBytes) { data, _, _, error in
                if let error { continuation.resume(throwing: error); return }
                guard let data, let request = HTTPRequest(data: data) else {
                    continuation.resume(throwing: MCPServerError.malformedRequest); return
                }
                continuation.resume(returning: request)
            }
        }
    }

    private func handle(_ request: HTTPRequest) async -> HTTPResponse {
        guard request.method == "POST", request.path == Self.endpointPath else { return .notFound }
        let hostName = (request.headers["host"] ?? "").split(separator: ":").first.map(String.init) ?? ""
        guard hostName == "127.0.0.1" || hostName == "localhost" || hostName == "[::1]" else { return .forbidden }
        if let origin = request.headers["origin"], origin != "http://127.0.0.1" && origin != "http://localhost" { return .forbidden }
        guard let authorization = request.headers["authorization"], authorization.hasPrefix("Bearer "),
              let expected = KeychainCredential.load(),
              Data(authorization.dropFirst(7).utf8) == expected else { return .unauthorized }
        guard request.body.count <= Self.maxBodyBytes else { return .payloadTooLarge }
        guard request.headers["content-type"]?.lowercased().contains("application/json") == true else { return .badRequest }
        guard request.headers["accept"]?.lowercased().contains("application/json") == true else { return .badRequest }
        guard let rpc = try? JSONDecoder().decode(JSONRPCRequest.self, from: request.body), rpc.jsonrpc == "2.0" else { return .badRequest }

        switch rpc.method {
        case "initialize":
            return .json(JSONRPCResponse(id: rpc.id, result: .object(["protocolVersion": .string("2026-07-28"), "capabilities": .object(["tools": .object([:])]), "serverInfo": .object(["name": .string("Meals"), "version": .string(Bundle.main.shortVersionString)])])))
        case "notifications/initialized":
            return .accepted
        case "tools/list":
            guard let tools = await makeReadOnlyTools() else { return .json(.error(id: rpc.id, code: -32001, message: "MCP authorization is unavailable")) }
            return .json(JSONRPCResponse(id: rpc.id, result: Self.toolList(for: tools)))
        case "tools/call":
            guard let tools = await makeReadOnlyTools() else { return .json(.error(id: rpc.id, code: -32001, message: "MCP authorization is unavailable")) }
            return await callTool(rpc, tools: tools)
        default:
            return .json(.error(id: rpc.id, code: -32601, message: "Method not found"))
        }
    }

    private func makeReadOnlyTools() async -> MCPReadOnlyTools? {
        guard let source = readOnlyDataSource,
              let provider = authorizationProvider,
              let authorization = await provider.currentMCPReadAuthorization() else { return nil }
        return MCPReadOnlyTools(authorization: authorization, dataSource: source)
    }

    private static func toolList(for tools: MCPReadOnlyTools) -> JSONValue {
        // The parameter schemas are intentionally explicit: clients cannot
        // infer a household identifier because household selection is local.
        let dateSchema: JSONValue = .object(["type": .string("string"), "format": .string("date-time")])
        let object = { (name: String, description: String, properties: [String: JSONValue], required: [String]) in
            JSONValue.object(["name": .string(name), "description": .string(description), "inputSchema": .object(["type": .string("object"), "properties": .object(properties), "required": .array(required.map(JSONValue.string)), "additionalProperties": .bool(false)])])
        }
        return .object(["tools": .array([
            object("get_meal_plan", "Read the selected household meal plan for a bounded date range.", ["startDate": dateSchema, "endDate": dateSchema], ["startDate", "endDate"]),
            object("list_grocery_lists", "List named and generated grocery lists for the selected household.", [:], []),
            object("get_grocery_list", "Read one household grocery list.", ["listID": .object(["type": .string("string"), "format": .string("uuid")]), "uncheckedOnly": .object(["type": .string("boolean")])], ["listID"]),
            object("search_dishes", "Search dishes in the selected household.", ["query": .object(["type": .string("string")]), "limit": .object(["type": .string("integer"), "minimum": .number(1), "maximum": .number(25)])], ["query"])
        ])])
    }

    private func callTool(_ rpc: JSONRPCRequest, tools: MCPReadOnlyTools) async -> HTTPResponse {
        guard case let .object(arguments) = rpc.params?["arguments"] ?? .object([:]),
              case let .string(name)? = rpc.params?["name"] else { return .json(.error(id: rpc.id, code: -32602, message: "tools/call requires name and arguments")) }
        do {
            let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
            let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
            let data = try JSONEncoder().encode(arguments)
            switch name {
            case "get_meal_plan":
                let value = try decoder.decode(MCPMealPlanArguments.self, from: data)
                return .json(.result(id: rpc.id, value: try await encodedToolResult(try await tools.getMealPlan(startDate: value.startDate, endDate: value.endDate), encoder: encoder)))
            case "list_grocery_lists":
                return .json(.result(id: rpc.id, value: try await encodedToolResult(try await tools.listGroceryLists(), encoder: encoder)))
            case "get_grocery_list":
                let value = try decoder.decode(MCPGroceryListArguments.self, from: data)
                return .json(.result(id: rpc.id, value: try await encodedToolResult(try await tools.getGroceryList(listID: value.listID, uncheckedOnly: value.uncheckedOnly ?? false), encoder: encoder)))
            case "search_dishes":
                let value = try decoder.decode(MCPSearchDishesArguments.self, from: data)
                return .json(.result(id: rpc.id, value: try await encodedToolResult(try await tools.searchDishes(query: value.query, limit: value.limit ?? 10), encoder: encoder)))
            default: return .json(.error(id: rpc.id, code: -32602, message: "Unknown tool"))
            }
        } catch let error as MCPReadError { return .json(.error(id: rpc.id, code: error == .unauthorized ? -32001 : -32004, message: String(describing: error))) }
        catch { return .json(.error(id: rpc.id, code: -32602, message: "Invalid tool arguments")) }
    }

    private func encodedToolResult<T: Encodable>(_ value: T, encoder: JSONEncoder) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: encoder.encode(value)) }

    private static var randomToken: String { UUID().uuidString.replacingOccurrences(of: "-", with: "") + UUID().uuidString }
}

private struct JSONRPCRequest: Decodable {
    let jsonrpc: String
    let id: JSONRPCID?
    let method: String
    let params: [String: JSONValue]?
}

private struct JSONRPCResponse: Encodable {
    let jsonrpc = "2.0"
    let id: JSONRPCID?
    let result: JSONValue?
    let error: [String: JSONValue]?
    init(id: JSONRPCID?, result: JSONValue) { self.id = id; self.result = result; self.error = nil }
    init(id: JSONRPCID?, error: [String: JSONValue]) { self.id = id; self.result = nil; self.error = error }
    static func result(id: JSONRPCID?, value: JSONValue) -> JSONRPCResponse {
        JSONRPCResponse(id: id, result: .object(["content": .array([.object(["type": .string("text"), "text": .string(value.jsonText)])]), "structuredContent": value]))
    }
    static func error(id: JSONRPCID?, code: Int, message: String) -> JSONRPCResponse {
        JSONRPCResponse(id: id, error: ["code": .number(Double(code)), "message": .string(message)])
    }
}

private enum JSONRPCID: Codable { case string(String), number(Int), null
    init(from decoder: Decoder) throws { let c = try decoder.singleValueContainer(); if let s = try? c.decode(String.self) { self = .string(s) } else if let n = try? c.decode(Int.self) { self = .number(n) } else { self = .null } }
    func encode(to encoder: Encoder) throws { var c = encoder.singleValueContainer(); switch self { case .string(let s): try c.encode(s); case .number(let n): try c.encode(n); case .null: try c.encodeNil() } }
}

private enum JSONValue: Codable { case string(String), number(Double), bool(Bool), object([String: JSONValue]), array([JSONValue]), null
    init(from decoder: Decoder) throws { let c = try decoder.singleValueContainer(); if c.decodeNil() { self = .null } else if let v = try? c.decode(String.self) { self = .string(v) } else if let v = try? c.decode(Bool.self) { self = .bool(v) } else if let v = try? c.decode(Double.self) { self = .number(v) } else if let v = try? c.decode([String: JSONValue].self) { self = .object(v) } else { self = .array(try c.decode([JSONValue].self)) } }
    func encode(to encoder: Encoder) throws { var c = encoder.singleValueContainer(); switch self { case .string(let v): try c.encode(v); case .number(let v): try c.encode(v); case .bool(let v): try c.encode(v); case .object(let v): try c.encode(v); case .array(let v): try c.encode(v); case .null: try c.encodeNil() } }
}

private extension JSONValue {
    var jsonText: String {
        guard let data = try? JSONEncoder().encode(self), let text = String(data: data, encoding: .utf8) else { return "null" }
        return text
    }
}

private struct MCPMealPlanArguments: Decodable {
    let startDate: Date
    let endDate: Date
}
private struct MCPGroceryListArguments: Decodable {
    let listID: UUID
    let uncheckedOnly: Bool?
}
private struct MCPSearchDishesArguments: Decodable {
    let query: String
    let limit: Int?
}

private struct HTTPRequest { let method: String; let path: String; let headers: [String: String]; let body: Data
    init?(data: Data) { guard let raw = String(data: data, encoding: .utf8), let split = raw.range(of: "\r\n\r\n") else { return nil }; let lines = raw[..<split.lowerBound].split(separator: "\r\n"); guard let first = lines.first?.split(separator: " "), first.count >= 2 else { return nil }; var h = [String: String](); for line in lines.dropFirst() { let p = line.split(separator: ":", maxSplits: 1); if p.count == 2 { h[p[0].lowercased()] = p[1].trimmingCharacters(in: .whitespaces) } }; let bodyStart = raw.distance(from: raw.startIndex, to: split.upperBound); self.method = String(first[0]); self.path = String(first[1]); self.headers = h; self.body = Data(raw.utf8.dropFirst(bodyStart)) }
}

private struct HTTPResponse { let data: Data
    static let accepted = HTTPResponse(status: "202 Accepted", body: Data())
    static let badRequest = HTTPResponse(status: "400 Bad Request", body: Data())
    static let forbidden = HTTPResponse(status: "403 Forbidden", body: Data())
    static let unauthorized = HTTPResponse(status: "401 Unauthorized", body: Data())
    static let notFound = HTTPResponse(status: "404 Not Found", body: Data())
    static let payloadTooLarge = HTTPResponse(status: "413 Payload Too Large", body: Data())
    init(status: String, body: Data) { data = Data("HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body }
    static func json(_ value: JSONRPCResponse) -> HTTPResponse { let data = (try? JSONEncoder().encode(value)) ?? Data(); return HTTPResponse(status: "200 OK", body: data) }
}

private enum MCPServerError: Error { case notAuthorized, malformedRequest }
private enum KeychainCredential {
    private static let service = Bundle.main.bundleIdentifier ?? "de.holgerkrupp.mealplan"
    private static let account = "mcp-loopback-bearer"
    static func load() -> Data? { let query = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account, kSecReturnData: true] as CFDictionary; var result: CFTypeRef?; guard SecItemCopyMatching(query, &result) == errSecSuccess else { return nil }; return result as? Data }
    static func save(_ data: Data) throws { delete(); let query = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account, kSecValueData: data] as CFDictionary; guard SecItemAdd(query, nil) == errSecSuccess else { throw MCPServerError.notAuthorized } }
    static func delete() { let query = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account] as CFDictionary; SecItemDelete(query) }
}

private extension Bundle { var shortVersionString: String { object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown" } }
#endif
