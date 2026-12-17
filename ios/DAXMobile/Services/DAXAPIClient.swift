import Foundation

enum DAXAPIError: LocalizedError {
    case badStatus(Int, String)
    case unauthorized
    case invalidResponse
    case invalidAddress
    case forbidden

    var errorDescription: String? {
        switch self {
        case .unauthorized: return "The gateway rejected the token."
        case .badStatus(let code, let body): return "Gateway error \(code): \(body)"
        case .invalidResponse: return "Unexpected response from the gateway."
        case .invalidAddress: return "That address doesn't look like a valid URL."
        case .forbidden: return "You don't have access to this."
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

    func setAcknowledged(alertID: String, _ acknowledged: Bool) async throws {
        let _: EmptyResponse = try await send("POST", "/api/alerts/\(alertID)/\(acknowledged ? "ack" : "unack")", body: Optional<String>.none)
    }

    func acknowledge(alertID: String) async throws {
        let _: EmptyResponse = try await send("POST", "/api/alerts/\(alertID)/ack", body: Optional<String>.none)
    }

    func home() async throws -> HomeResponse { try await get("/api/home") }

    func inbox() async throws -> InboxResponse { try await get("/api/inbox") }
    func ops() async throws -> OpsResponse { try await get("/api/ops") }

    // People & sign-in
    func me() async throws -> MeResponse { try await send("GET", "/api/me", body: Optional<String>.none, raw: true) }
    func users() async throws -> UsersResponse { try await send("GET", "/api/users", body: Optional<String>.none, raw: true) }

    func saveUser(_ user: DAXUser) async throws -> DAXUser {
        try await send("PUT", "/api/users/\(user.id)", body: user, raw: true)
    }

    func deleteUser(id: String) async throws {
        let _: EmptyResponse = try await send("DELETE", "/api/users/\(id)", body: Optional<String>.none)
    }

    func invite(userID: String) async throws -> InviteResponse {
        try await send("POST", "/api/users/\(userID)/invite", body: Optional<String>.none, raw: true)
    }

    func signOutEverywhere(userID: String) async throws {
        let _: EmptyResponse = try await send("POST", "/api/users/\(userID)/signout", body: Optional<String>.none)
    }

    /// First sign-in with an invite code. Needs no token, so it's static.
    static func redeem(baseURL: URL, code: String, deviceName: String) async throws -> RedeemResponse {
        var request = URLRequest(url: baseURL.appendingPathComponent("/api/auth/redeem"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["code": code, "device_name": deviceName])
        request.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw DAXAPIError.invalidResponse }
        if http.statusCode == 401 { throw DAXAPIError.badStatus(401, "That invite code is wrong, used or expired.") }
        guard (200..<300).contains(http.statusCode) else {
            throw DAXAPIError.badStatus(http.statusCode, String(data: data.prefix(300), encoding: .utf8) ?? "")
        }
        return try rawDecoder.decode(RedeemResponse.self, from: data)
    }
    func lists() async throws -> ListsResponse { try await get("/api/lists") }

    func saveList(_ list: DAXList) async throws {
        let _: EmptyResponse = try await send("PUT", "/api/lists/\(list.id)", body: list)
    }

    func deleteList(id: String) async throws {
        let _: EmptyResponse = try await send("DELETE", "/api/lists/\(id)", body: Optional<String>.none)
    }
    func requestDeletion() async throws {
        let _: EmptyResponse = try await send("POST", "/api/me/deletion", body: Optional<String>.none)
    }

    func setDeletionHold(userID: String, hold: Bool, reason: String?) async throws -> DAXUser {
        struct Body: Encodable { let hold: Bool; let reason: String? }
        return try await send("POST", "/api/users/\(userID)/deletion/hold", body: Body(hold: hold, reason: reason), raw: true)
    }

    func cancelDeletion(userID: String) async throws -> DAXUser {
        try await send("POST", "/api/users/\(userID)/deletion/cancel", body: Optional<String>.none, raw: true)
    }

    func backups() async throws -> BackupStatus { try await get("/api/backups") }
    func backupNow() async throws -> BackupItem { try await send("POST", "/api/backups", body: Optional<String>.none, timeout: 120) }

    func placesToWatch() async throws -> PlacesWatchResponse { try await get("/api/places/watch") }
    func passing(place: String, name: String, speed: Double?) async throws -> PlaceDecision {
        struct Body: Encodable { let place: String; let name: String; let speed: Double? }
        return try await send("POST", "/api/places/nearby", body: Body(place: place, name: name, speed: speed), timeout: 60)
    }

    struct TokenResponse: Decodable { let token: String }
    func ownerDevice(name: String) async throws -> TokenResponse {
        struct Body: Encodable { let deviceName: String }
        return try await send("POST", "/api/auth/owner-device", body: Body(deviceName: name))
    }

    // Sentry
    func sentry() async throws -> SentryOverview { try await get("/api/sentry") }
    func sentryDevices() async throws -> SentryDevicesResponse { try await get("/api/sentry/devices") }
    func enrollSentry(name: String) async throws -> SentryEnrollResponse {
        struct Body: Encodable { let name: String }
        return try await send("POST", "/api/sentry/machines", body: Body(name: name))
    }
    func removeSentry(id: String) async throws {
        let _: EmptyResponse = try await send("DELETE", "/api/sentry/machines/\(id)", body: Optional<String>.none)
    }
    func setSentry(id: String, setting: String, on: Bool) async throws {
        struct Body: Encodable { let learning: Bool }
        let _: EmptyResponse = try await send("POST", "/api/sentry/machines/\(id)/\(setting)", body: Body(learning: on))
    }
    func decideSentry(machineID: String, deviceID: String, kind: String, decision: String,
                      description: String?, note: String?) async throws {
        struct Body: Encodable {
            let machineId: String, deviceId: String, kind: String, decision: String
            let description: String?, note: String?
        }
        let _: EmptyResponse = try await send("POST", "/api/sentry/devices", body: Body(
            machineId: machineID, deviceId: deviceID, kind: kind, decision: decision, description: description, note: note))
    }
    func forgetSentry(machineID: String, deviceID: String) async throws {
        let path = "/api/sentry/devices/\(machineID)/" + (deviceID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? deviceID)
        let _: EmptyResponse = try await send("DELETE", path, body: Optional<String>.none)
    }

    func devices() async throws -> DevicesResponse { try await get("/api/devices") }
    func signOutDevice(id: String) async throws {
        let _: EmptyResponse = try await send("DELETE", "/api/devices/\(id)", body: Optional<String>.none)
    }

    func directory() async throws -> DirectoryResponse { try await get("/api/people/directory") }
    func activity() async throws -> ActivityResponse { try await get("/api/activity") }
    func presence() async throws -> PresenceResponse { try await get("/api/presence") }

    func reportPresence(home: Bool) async throws {
        struct Body: Encodable { let home: Bool }
        let _: EmptyResponse = try await send("POST", "/api/presence", body: Body(home: home))
    }

    func power(node: String, kind: String, vmid: Int, action: String) async throws {
        let _: EmptyResponse = try await send("POST", "/api/guests/\(node)/\(kind)/\(vmid)/\(action)", body: Optional<String>.none, timeout: 30)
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

    /// Coders without key conversion, for types whose keys are spelled out (e.g. people, whose
    /// permission keys like "area.living_room" must not be camel-cased).
    private static let rawDecoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }()
    private static let rawEncoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }()

    private func send<T: Decodable, B: Encodable>(_ method: String, _ path: String, body: B?, timeout: TimeInterval = 20, raw: Bool = false) async throws -> T {
        var request = URLRequest(url: config.baseURL.appendingPathComponent(path))
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = try (raw ? Self.rawEncoder : encoder).encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where method == "GET" && error.code != .cancelled {
            // Unreachable: show the last known answer, and let the app say it isn't live.
            guard let (cached, _) = OfflineCache.load(path: path, config: config) else { throw error }
            return try (raw ? Self.rawDecoder : decoder).decode(T.self, from: cached)
        }
        guard let http = response as? HTTPURLResponse else { throw DAXAPIError.invalidResponse }
        if http.statusCode == 401 { throw DAXAPIError.unauthorized }
        if http.statusCode == 403 { throw DAXAPIError.forbidden }
        guard (200..<300).contains(http.statusCode) else {
            throw DAXAPIError.badStatus(http.statusCode, String(data: data.prefix(300), encoding: .utf8) ?? "")
        }
        if T.self == EmptyResponse.self, data.isEmpty || data == Data("null".utf8) {
            return EmptyResponse() as! T
        }
        let decoded = try (raw ? Self.rawDecoder : decoder).decode(T.self, from: data)
        if method == "GET" { OfflineCache.save(data, path: path, config: config) }
        return decoded
    }
}
