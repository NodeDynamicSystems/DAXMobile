import Foundation

enum DAXAPIError: LocalizedError {
    case badStatus(Int, String)
    case unauthorized
    case invalidResponse
    case invalidAddress

    var errorDescription: String? {
        switch self {
        case .unauthorized: return "The gateway rejected the token."
        case .badStatus(let code, let body): return "Gateway error \(code): \(body)"
        case .invalidResponse: return "Unexpected response from the gateway."
        case .invalidAddress: return "That address doesn't look like a valid URL."
        }
    }
}

/// Talks to the DAX gateway over HTTPS (or HTTP on the tailnet/LAN).
final class DAXAPIClient {
    let config: DAXServerConfig
    private let session: URLSession
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }()
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }()

    init(config: DAXServerConfig) {
        self.config = config
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 180   // LLM replies can be slow
        cfg.waitsForConnectivity = false
        self.session = URLSession(configuration: cfg)
    }

    func health() async throws -> GatewayHealth { try await get("/api/health") }
    func summary() async throws -> Summary { try await get("/api/summary") }
    func nodes() async throws -> NodesResponse { try await get("/api/nodes") }
    func monitors() async throws -> MonitorsResponse { try await get("/api/monitors") }
    func alerts() async throws -> AlertsResponse { try await get("/api/alerts") }

    func acknowledge(alertID: String) async throws {
        let _: EmptyResponse = try await send("POST", "/api/alerts/\(alertID)/ack", body: Optional<String>.none)
    }

    func home() async throws -> HomeResponse { try await get("/api/home") }

    func inbox() async throws -> InboxResponse { try await get("/api/inbox") }
    func ops() async throws -> OpsResponse { try await get("/api/ops") }
    func lists() async throws -> ListsResponse { try await get("/api/lists") }

    func saveList(_ list: DAXList) async throws {
        let _: EmptyResponse = try await send("PUT", "/api/lists/\(list.id)", body: list)
    }

    func deleteList(id: String) async throws {
        let _: EmptyResponse = try await send("DELETE", "/api/lists/\(id)", body: Optional<String>.none)
    }
    func cameras() async throws -> CamerasResponse { try await get("/api/cameras") }
    func cameraEvents() async throws -> CameraEventsResponse { try await get("/api/cameras/events") }

    /// Raw bytes, e.g. a camera snapshot.
    func data(_ pathAndQuery: String) async throws -> Data {
        guard let url = URL(string: config.baseURL.absoluteString + pathAndQuery) else { throw DAXAPIError.invalidAddress }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw DAXAPIError.invalidResponse
        }
        return data
    }
    func links() async throws -> LinksResponse { try await get("/api/links") }

    func setInboxRead(id: String, read: Bool) async throws {
        let _: EmptyResponse = try await send("POST", "/api/inbox/\(id)/\(read ? "read" : "unread")", body: Optional<String>.none)
    }

    func deleteInbox(id: String) async throws {
        let _: EmptyResponse = try await send("DELETE", "/api/inbox/\(id)", body: Optional<String>.none)
    }

    func homeAction(entityId: String, action: String, value: Double? = nil) async throws -> HomeActionResponse {
        try await send("POST", "/api/home/action", body: HomeActionRequest(entityId: entityId, action: action, value: value))
    }

    func confirm(_ pending: PendingAction) async throws -> HomeActionResponse {
        try await send("POST", "/api/actions/\(pending.id)/confirm", body: Optional<String>.none)
    }

    func cancel(_ pending: PendingAction) async throws {
        let _: EmptyResponse = try await send("POST", "/api/actions/\(pending.id)/cancel", body: Optional<String>.none)
    }

    private struct HomeActionRequest: Encodable {
        let entityId: String
        let action: String
        let value: Double?
    }

    func chat(messages: [ChatMessage], context: DeviceContext) async throws -> ChatResponse {
        try await send("POST", "/api/chat", body: ChatRequest(messages: messages.map { APIMessage(role: $0.role, content: $0.content) }, context: context), timeout: 170)
    }

    // MARK: - Plumbing

    private struct EmptyResponse: Decodable {}

    private func get<T: Decodable>(_ path: String) async throws -> T {
        try await send("GET", path, body: Optional<String>.none)
    }

    private func send<T: Decodable, B: Encodable>(_ method: String, _ path: String, body: B?, timeout: TimeInterval = 20) async throws -> T {
        var request = URLRequest(url: config.baseURL.appendingPathComponent(path))
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = try encoder.encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw DAXAPIError.invalidResponse }
        if http.statusCode == 401 || http.statusCode == 403 { throw DAXAPIError.unauthorized }
        guard (200..<300).contains(http.statusCode) else {
            throw DAXAPIError.badStatus(http.statusCode, String(data: data.prefix(300), encoding: .utf8) ?? "")
        }
        if T.self == EmptyResponse.self, data.isEmpty || data == Data("null".utf8) {
            return EmptyResponse() as! T
        }
        return try decoder.decode(T.self, from: data)
    }
}
