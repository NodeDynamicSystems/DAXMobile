import Foundation

// Shapes returned by the DAX gateway (see gateway/app/main.py).
// The decoder uses snake_case conversion and Unix-epoch dates.

struct GatewayHealth: Decodable {
    let status: String
    let version: String
    let llm: Bool
    let proxmox: Bool
    let kuma: Bool
    var homeAssistant: Bool? = nil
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
    var status: String       // "running", "stopped", ...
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
    var sentry: SentryRef? = nil

    /// The device a Sentry alert is about, so the alert can open Approve / Deny.
    struct SentryRef: Decodable, Hashable {
        let machineId: String
        let deviceId: String
    }

    /// The decision screen's view of this alert.
    var sentryEvent: SentryEventItem? {
        guard let sentry else { return nil }
        let machine = title.components(separatedBy: " on ").last
        let description = message.components(separatedBy: ". If this").first
        return SentryEventItem(id: id, machineId: sentry.machineId, at: createdAt,
                               kind: sentry.deviceId.hasPrefix("usb:") ? "usb" : "net",
                               action: sentry.deviceId.hasPrefix("usb:") ? "added" : "link_up",
                               deviceId: sentry.deviceId, description: description, trusted: false, machine: machine)
    }
}

struct AlertsResponse: Decodable {
    let alerts: [DAXAlert]
}

struct ChatMessage: Codable, Identifiable, Hashable {
    var id = UUID()
    let role: String         // "user" or "assistant"
    let content: String
    var toolsUsed: [String] = []
    var pendingActions: [PendingAction] = []
    var viaVoice = false
    var createdAt = Date()
}

/// What the gateway receives for each turn: only role and text.
struct APIMessage: Encodable {
    let role: String
    let content: String
}

/// A saved Ask DAX conversation, kept on the phone for History.
struct Conversation: Codable, Identifiable, Hashable {
    var id = UUID()
    var messages: [ChatMessage]
    var createdAt = Date()
    var updatedAt = Date()

    var title: String {
        let first = messages.first { $0.role == "user" }?.content ?? "New conversation"
        return first.count > 60 ? String(first.prefix(57)) + "…" : first
    }
    var preview: String {
        messages.last { $0.role == "assistant" }?.content
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "\n", with: " ") ?? ""
    }
    var usedVoice: Bool { messages.contains { $0.viaVoice } }
}

struct ChatRequest: Encodable {
    let messages: [APIMessage]
    let context: DeviceContext
}

struct ChatResponse: Decodable {
    let reply: String
    let toolsUsed: [String]
    var pendingActions: [PendingAction]? = nil
}

/// A device change Ask DAX proposed. Nothing happens until it's confirmed.
struct PendingAction: Codable, Identifiable, Hashable {
    let id: String
    let entityId: String
    let action: String
    let value: Double?
    let description: String
    let requiresBiometrics: Bool
}

// MARK: - Home Assistant

struct HomeArea: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
}

struct HomeEntity: Decodable, Identifiable, Hashable {
    var id: String { entityId }
    let entityId: String
    let domain: String
    let name: String
    var state: String
    let area: String?
    let deviceClass: String?
    let unit: String?
    var brightnessPct: Int?
    let currentTemperature: Double?
    var targetTemperature: Double?
    let hvacAction: String?
    let lastChanged: Date?

    var isOn: Bool {
        switch domain {
        case "lock": return state == "unlocked" || state == "open"
        case "cover": return state == "open" || state == "opening"
        case "climate": return state != "off"
        default: return state == "on"
        }
    }

    var isUnavailable: Bool { state == "unavailable" || state == "unknown" && domain != "scene" && domain != "script" }
}

struct HomeResponse: Decodable {
    let areas: [HomeArea]
    let entities: [HomeEntity]
}

struct HomeActionResponse: Decodable {
    let ok: Bool
    let entity: HomeEntity?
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
