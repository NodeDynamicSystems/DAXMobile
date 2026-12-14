import Foundation

// Shapes returned by the DAX gateway (see gateway/app/main.py).
// The decoder uses snake_case conversion and Unix-epoch dates.

struct GatewayHealth: Decodable {
    let status: String
    let version: String
    let llm: Bool
    let proxmox: Bool
    let kuma: Bool
}

struct Summary: Decodable {
    let nodesOnline: Int
    let nodesTotal: Int
    let guestsRunning: Int
    let guestsTotal: Int
    let monitorsUp: Int
    let monitorsTotal: Int
    let activeAlerts: Int
    let errors: [String]
}

struct ProxmoxNode: Decodable, Identifiable, Hashable {
    var id: String { name }
    let name: String
    let status: String
    let cpu: Double          // 0...1
    let memUsed: Double      // bytes
    let memTotal: Double
    let diskUsed: Double
    let diskTotal: Double
    let uptime: Double       // seconds

    var isOnline: Bool { status == "online" }
    var memFraction: Double { memTotal > 0 ? memUsed / memTotal : 0 }
    var diskFraction: Double { diskTotal > 0 ? diskUsed / diskTotal : 0 }
}

struct ProxmoxGuest: Decodable, Identifiable, Hashable {
    var id: String { "\(node)-\(vmid)" }
    let vmid: Int
    let name: String
    let type: String         // "qemu" or "lxc"
    let node: String
    let status: String       // "running", "stopped", ...
    let cpu: Double
    let mem: Double
    let maxmem: Double
    let uptime: Double

    var isRunning: Bool { status == "running" }
}

struct NodesResponse: Decodable {
    let nodes: [ProxmoxNode]
    let guests: [ProxmoxGuest]
}

struct Monitor: Decodable, Identifiable, Hashable {
    var id: String { name + (url ?? "") }
    let name: String
    let type: String
    let url: String?
    let status: String       // "up", "down", "pending", "maintenance"
    let responseMs: Double?
}

struct MonitorsResponse: Decodable {
    let monitors: [Monitor]
}

struct DAXAlert: Decodable, Identifiable, Hashable {
    let id: String
    let severity: String     // "critical", "warning", "info"
    let title: String
    let message: String
    let source: String
    let createdAt: Date
    let acknowledged: Bool
}

struct AlertsResponse: Decodable {
    let alerts: [DAXAlert]
}

struct ChatMessage: Codable, Identifiable, Hashable {
    var id = UUID()
    let role: String         // "user" or "assistant"
    let content: String
    var toolsUsed: [String] = []

    enum CodingKeys: String, CodingKey { case role, content }
}

struct ChatRequest: Encodable {
    let messages: [ChatMessage]
    let context: DeviceContext
}

struct ChatResponse: Decodable {
    let reply: String
    let toolsUsed: [String]
}

struct DeviceContext: Encodable {
    var now: String
    var timezone: String
    var location: Location?
    var upcomingEvents: [Event]?
    var openReminders: [String]?

    struct Location: Encodable {
        let latitude: Double
        let longitude: Double
        let accuracyM: Double
        let placeName: String?
    }

    struct Event: Encodable {
        let title: String
        let start: String
        let end: String
        let location: String?
        let allDay: Bool
    }
}
