import Foundation

// Shared by the iPhone app and the Apple Watch app. The Watch can't join Tailscale,
// so it talks to the iPhone over WatchConnectivity and the iPhone talks to DAX.

/// Everything the Watch shows, sent by the iPhone whenever it changes.
struct WatchSnapshot: Codable, Equatable {
    var generatedAt = Date()
    var demo = false
    var paired = true
    var servicesUp = 0
    var servicesTotal = 0
    var nodesOnline = 0
    var nodesTotal = 0
    var insideTemperature: Double? = nil
    var upsBattery: Double? = nil
    var unread = 0
    var alerts: [WatchAlert] = []
    var lists: [WatchList] = []
    var devices: [WatchDevice] = []
}

struct WatchAlert: Codable, Identifiable, Equatable {
    let id: String
    let title: String
    let severity: String
    let date: Date
}

struct WatchList: Codable, Identifiable, Equatable {
    let id: String
    let title: String
    let icon: String
    var items: [WatchListItem]
}

struct WatchListItem: Codable, Identifiable, Equatable {
    let id: String
    let text: String
    var done: Bool
}

struct WatchDevice: Codable, Identifiable, Equatable {
    var id: String { entityId }
    let entityId: String
    let name: String
    let domain: String
    var isOn: Bool
    let state: String
}

struct WatchPending: Codable, Identifiable, Equatable {
    let id: String
    let description: String
    let requiresBiometrics: Bool
}

/// DAX's answer to something said on the Watch.
struct WatchReply: Codable, Equatable {
    let text: String
    let pending: [WatchPending]
}

/// Requests from the Watch to the iPhone.
enum WatchRequest: Codable {
    case snapshot
    case ask(String)
    case toggleListItem(listID: String, itemID: String)
    case toggleDevice(entityId: String)
    case confirm(pendingID: String)
    case cancel(pendingID: String)
    case acknowledge(alertID: String)
}

enum WatchCoding {
    static let key = "payload"

    static func encode<T: Encodable>(_ value: T) -> [String: Any] {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(value) else { return [:] }
        return [key: data]
    }

    static func decode<T: Decodable>(_ type: T.Type, from message: [String: Any]) -> T? {
        guard let data = message[key] as? Data else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(T.self, from: data)
    }
}

extension WatchSnapshot {
    /// What the Watch shows before the iPhone has sent anything (and in screenshots).
    static var sample: WatchSnapshot {
        let now = Date()
        return WatchSnapshot(
            generatedAt: now, demo: true, servicesUp: 6, servicesTotal: 8, nodesOnline: 2, nodesTotal: 3,
            insideTemperature: 21.4, upsBattery: 100, unread: 3,
            alerts: [
                WatchAlert(id: "a1", title: "Frigate NVR is down", severity: "critical", date: now.addingTimeInterval(-11 * 60)),
                WatchAlert(id: "a2", title: "pve-r740 memory at 79%", severity: "warning", date: now.addingTimeInterval(-52 * 60)),
            ],
            lists: [
                WatchList(id: "groceries", title: "Groceries", icon: "cart.fill", items: [
                    WatchListItem(id: "1", text: "Milk", done: false),
                    WatchListItem(id: "2", text: "Eggs", done: false),
                    WatchListItem(id: "3", text: "Coffee beans", done: false),
                    WatchListItem(id: "4", text: "Paper towels", done: true),
                ]),
                WatchList(id: "hardware", title: "Hardware store", icon: "wrench.and.screwdriver.fill", items: [
                    WatchListItem(id: "5", text: "Cat6 patch cables", done: false),
                    WatchListItem(id: "6", text: "Velcro cable ties", done: false),
                ]),
            ],
            devices: [
                WatchDevice(entityId: "light.living_room_lamps", name: "Lamps", domain: "light", isOn: true, state: "on"),
                WatchDevice(entityId: "light.kitchen", name: "Kitchen Lights", domain: "light", isOn: true, state: "on"),
                WatchDevice(entityId: "light.porch", name: "Porch Light", domain: "light", isOn: false, state: "off"),
                WatchDevice(entityId: "lock.front_door", name: "Front Door", domain: "lock", isOn: false, state: "locked"),
                WatchDevice(entityId: "cover.garage_door", name: "Garage Door", domain: "cover", isOn: false, state: "closed"),
                WatchDevice(entityId: "scene.movie_night", name: "Movie Night", domain: "scene", isOn: false, state: "unknown"),
            ])
    }
}
