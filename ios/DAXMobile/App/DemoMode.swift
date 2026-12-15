import Foundation

/// Demo mode runs the whole app on sample data, with no gateway or Tailscale.
/// You can turn it on from the pairing screen ("Explore with sample data") and
/// off again in Settings. CI screenshots also switch it on with launch arguments:
///
///   -DAXDemo YES             turn demo mode on for this launch
///   -DAXTab <0...4>          open a tab (Overview, House, Nodes, Ask DAX, Alerts)
///   -DAXScreen <name>        lock | pairing | permissions | settings | services
enum DemoMode {
    private static let storedKey = "dax.demoMode"

    /// Launched by the screenshot script.
    static let isScreenshotRun = ProcessInfo.processInfo.arguments.contains("-DAXDemo")

    /// True for screenshot runs and while the user has demo mode switched on.
    static var isOn: Bool { isScreenshotRun || UserDefaults.standard.bool(forKey: storedKey) }

    static func setEnabled(_ on: Bool) { UserDefaults.standard.set(on, forKey: storedKey) }

    static var tab: Int { UserDefaults.standard.integer(forKey: "DAXTab") }
    static var screen: String? { isScreenshotRun ? UserDefaults.standard.string(forKey: "DAXScreen") : nil }

    /// Proxmox reports binary sizes: a 128 GB server is 128 GiB of bytes.
    private static let gib = 1_073_741_824.0

    static let config = DAXServerConfig(baseURL: URL(string: "https://dax-gateway.tailnet.ts.net")!, token: "demo")

    static let health = GatewayHealth(status: "ok", version: "0.2.0", llm: true, proxmox: true, kuma: true, homeAssistant: true)

    static let nodes: [ProxmoxNode] = [
        ProxmoxNode(name: "pve-r720", status: "online", cpu: 0.07, memUsed: 41 * gib, memTotal: 128 * gib,
                    diskUsed: 31 * gib, diskTotal: 94 * gib, uptime: 12 * 86_400 + 7 * 3600),
        ProxmoxNode(name: "pve-r740", status: "online", cpu: 0.38, memUsed: 201 * gib, memTotal: 256 * gib,
                    diskUsed: 58 * gib, diskTotal: 94 * gib, uptime: 36 * 86_400 + 2 * 3600),
        ProxmoxNode(name: "pve-nuc", status: "offline", cpu: 0, memUsed: 0, memTotal: 0,
                    diskUsed: 0, diskTotal: 0, uptime: 0),
    ]

    static let guests: [ProxmoxGuest] = [
        guest(101, "uptime-kuma", "lxc", "pve-r720", "running", 0.01, 0.3 * gib, 1 * gib),
        guest(102, "adguard", "lxc", "pve-r720", "running", 0.02, 0.2 * gib, 0.5 * gib),
        guest(103, "dax-gateway", "lxc", "pve-r720", "running", 0.01, 0.15 * gib, 1 * gib),
        guest(110, "home-assistant", "qemu", "pve-r720", "running", 0.04, 3.1 * gib, 4 * gib),
        guest(200, "llama", "qemu", "pve-r740", "running", 0.71, 96 * gib, 128 * gib),
        guest(201, "jellyfin", "qemu", "pve-r740", "running", 0.12, 6.4 * gib, 8 * gib),
        guest(202, "nextcloud", "qemu", "pve-r740", "running", 0.03, 5.2 * gib, 8 * gib),
        guest(203, "frigate", "lxc", "pve-r740", "stopped", 0, 0, 8 * gib),
        guest(204, "win11-lab", "qemu", "pve-r740", "stopped", 0, 0, 16 * gib),
    ]

    static let monitors: [Monitor] = [
        Monitor(name: "Frigate NVR", type: "http", url: "https://frigate.home.lan", status: "down", responseMs: nil),
        Monitor(name: "Nextcloud", type: "http", url: "https://cloud.home.lan", status: "pending", responseMs: nil),
        Monitor(name: "AdGuard DNS", type: "dns", url: "10.0.0.2:53", status: "up", responseMs: 3),
        Monitor(name: "Home Assistant", type: "http", url: "https://ha.home.lan", status: "up", responseMs: 48),
        Monitor(name: "Jellyfin", type: "http", url: "https://jellyfin.home.lan", status: "up", responseMs: 61),
        Monitor(name: "Llama API", type: "http", url: "http://10.0.0.40:11434", status: "up", responseMs: 22),
        Monitor(name: "Proxmox r740", type: "http", url: "https://10.0.0.11:8006", status: "up", responseMs: 35),
        Monitor(name: "Router (Omada)", type: "ping", url: "10.0.0.1", status: "up", responseMs: 1),
    ]

    static var alerts: [DAXAlert] {
        [
            DAXAlert(id: "a1", severity: "critical", title: "Frigate NVR is down",
                     message: "connect ECONNREFUSED 10.0.0.23:5000", source: "Uptime Kuma",
                     createdAt: Date().addingTimeInterval(-11 * 60), acknowledged: false),
            DAXAlert(id: "a2", severity: "warning", title: "pve-r740 memory at 79%",
                     message: "llama VM is using 96 GB of 128 GB", source: "DAX gateway",
                     createdAt: Date().addingTimeInterval(-52 * 60), acknowledged: false),
            DAXAlert(id: "a3", severity: "info", title: "Jellyfin is back up",
                     message: "200 - OK", source: "Uptime Kuma",
                     createdAt: Date().addingTimeInterval(-5 * 3600), acknowledged: true),
        ]
    }

    static var summary: Summary {
        Summary(nodesOnline: nodes.filter(\.isOnline).count, nodesTotal: nodes.count,
                guestsRunning: guests.filter(\.isRunning).count, guestsTotal: guests.count,
                monitorsUp: monitors.filter { $0.status == "up" }.count, monitorsTotal: monitors.count,
                activeAlerts: alerts.filter { !$0.acknowledged }.count, errors: [])
    }

    static let chat: [ChatMessage] = [
        ChatMessage(role: "user", content: "Is everything healthy?"),
        ChatMessage(role: "assistant", content: """
            Mostly. **Frigate NVR is down**: its container on pve-r740 is stopped, so Uptime Kuma can't reach port 5000. Nextcloud is pending after a slow response.

            Both online nodes are fine: r740 is at 38% CPU and 79% memory (the llama VM is using 96 GB), r720 is nearly idle. pve-nuc is offline.
            """, toolsUsed: ["get_infrastructure_summary", "list_service_monitors", "list_proxmox_guests"]),
        ChatMessage(role: "user", content: "What's on my calendar today?"),
        ChatMessage(role: "assistant", content: """
            Two things:
            - **10:00–10:30** Call with the ISP about the fibre install
            - **14:00** Dentist, Main St.

            Your 13:00 slot is free if you want to restart Frigate before you leave.
            """, toolsUsed: []),
        ChatMessage(role: "user", content: "Turn off the kitchen lights and close the garage"),
        ChatMessage(role: "assistant", content: "Two changes are waiting for you to confirm:",
                    toolsUsed: ["list_home_devices", "control_home_device"],
                    pendingActions: [
                        PendingAction(id: "p1", entityId: "light.kitchen", action: "turn_off", value: nil,
                                      description: "Turn off Kitchen Lights", requiresBiometrics: false),
                        PendingAction(id: "p2", entityId: "cover.garage_door", action: "close", value: nil,
                                      description: "Close Garage Door", requiresBiometrics: false),
                    ]),
    ]

    static let home = HomeResponse(
        areas: ["Living Room", "Kitchen", "Bedroom", "Garage", "Outside"].map {
            HomeArea(id: $0.lowercased().replacingOccurrences(of: " ", with: "_"), name: $0)
        },
        entities: [
            ha("light.living_room_lamps", "light", "Lamps", "on", "Living Room", brightness: 60),
            ha("light.living_room_ceiling", "light", "Ceiling", "off", "Living Room"),
            ha("scene.movie_night", "scene", "Movie Night", "unknown", "Living Room"),
            ha("sensor.living_room_temperature", "sensor", "Temperature", "21.4", "Living Room", deviceClass: "temperature", unit: "°C"),
            ha("climate.main_floor", "climate", "Thermostat", "heat", "Living Room", current: 21.4, target: 21.5, hvacAction: "heating"),
            ha("light.kitchen", "light", "Kitchen Lights", "on", "Kitchen", brightness: 100),
            ha("light.kitchen_under_cabinet", "light", "Under Cabinet", "off", "Kitchen"),
            ha("switch.coffee_maker", "switch", "Coffee Maker", "off", "Kitchen"),
            ha("binary_sensor.kitchen_window", "binary_sensor", "Window", "on", "Kitchen", deviceClass: "window"),
            ha("light.bedroom", "light", "Bedside", "off", "Bedroom"),
            ha("fan.bedroom", "fan", "Ceiling Fan", "on", "Bedroom"),
            ha("sensor.bedroom_humidity", "sensor", "Humidity", "41", "Bedroom", deviceClass: "humidity", unit: "%"),
            ha("cover.garage_door", "cover", "Garage Door", "closed", "Garage", deviceClass: "garage"),
            ha("switch.server_rack_fan", "switch", "Rack Fan", "on", "Garage"),
            ha("sensor.rack_power", "sensor", "Rack Power", "412", "Garage", deviceClass: "power", unit: "W"),
            ha("lock.front_door", "lock", "Front Door", "locked", "Outside"),
            ha("binary_sensor.back_door", "binary_sensor", "Back Door", "off", "Outside", deviceClass: "door"),
            ha("binary_sensor.driveway_motion", "binary_sensor", "Driveway Motion", "off", "Outside", deviceClass: "motion"),
            ha("light.porch", "light", "Porch Light", "on", "Outside", brightness: 40),
        ]
    )

    private static func ha(_ id: String, _ domain: String, _ name: String, _ state: String, _ area: String,
                           deviceClass: String? = nil, unit: String? = nil, brightness: Int? = nil,
                           current: Double? = nil, target: Double? = nil, hvacAction: String? = nil) -> HomeEntity {
        HomeEntity(entityId: id, domain: domain, name: name, state: state, area: area, deviceClass: deviceClass,
                   unit: unit, brightnessPct: brightness, currentTemperature: current, targetTemperature: target,
                   hvacAction: hvacAction, lastChanged: Date().addingTimeInterval(-3600))
    }

    /// Canned answers so Ask DAX can be tried without the gateway or Llama.
    static func reply(to text: String) -> ChatMessage {
        let q = text.lowercased()
        func answer(_ content: String, _ tools: [String] = [], _ actions: [PendingAction] = []) -> ChatMessage {
            ChatMessage(role: "assistant", content: content, toolsUsed: tools, pendingActions: actions)
        }
        func pending(_ id: String, _ action: String, _ description: String, biometrics: Bool = false) -> PendingAction {
            PendingAction(id: UUID().uuidString, entityId: id, action: action, value: nil,
                          description: description, requiresBiometrics: biometrics)
        }

        if q.contains("light") && (q.contains("off") || q.contains("on")) {
            let turnOn = q.contains(" on") && !q.contains("off")
            let lights = home.entities.filter { $0.domain == "light" && (turnOn ? !$0.isOn : $0.isOn) }
            guard !lights.isEmpty else { return answer("All the lights are already \(turnOn ? "on" : "off").", ["list_home_devices"]) }
            return answer("\(lights.count) light\(lights.count == 1 ? "" : "s") to switch \(turnOn ? "on" : "off"). Confirm each one:",
                          ["list_home_devices", "control_home_device"],
                          lights.map { pending($0.entityId, turnOn ? "turn_on" : "turn_off", "\(turnOn ? "Turn on" : "Turn off") \($0.name)") })
        }
        if q.contains("unlock") {
            return answer("Unlocking needs Face ID when you confirm:", ["control_home_device"],
                          [pending("lock.front_door", "unlock", "Unlock Front Door", biometrics: true)])
        }
        if q.contains("lock") || q.contains("door") {
            return answer("The **front door is locked**. The back door is closed, and the **kitchen window is open**.", ["list_home_devices"])
        }
        if q.contains("garage") {
            return answer("The garage door is closed. Want me to open it?", ["list_home_devices"])
        }
        if q.contains("temp") || q.contains("thermostat") || q.contains("warm") || q.contains("cold") {
            return answer("It's **21.4°** in the living room, heating towards 21.5°. The bedroom is at 41% humidity.", ["list_home_devices"])
        }
        if q.contains("calendar") || q.contains("today") || q.contains("schedule") {
            return answer("Today: **10:00** call with the ISP about the fibre install, and **14:00** dentist on Main St.")
        }
        if q.contains("brief") || q.contains("morning") {
            return answer("""
                Good morning. Two things need attention: **Frigate NVR is down** and pve-r740 memory is at 79%. \
                3 lights are on and the kitchen window is open. Today you have the ISP call at 10:00 and the dentist at 14:00.
                """, ["get_infrastructure_summary", "list_home_devices"])
        }
        if q.contains("memory") || q.contains("vm") || q.contains("ram") {
            return answer("The **llama VM** uses the most memory: 96 GB of 128 GB on pve-r740. Next are jellyfin (6.4 GB) and nextcloud (5.2 GB).",
                          ["list_proxmox_guests"])
        }
        if q.contains("health") || q.contains("down") || q.contains("status") || q.contains("server") {
            return answer("Mostly fine. **Frigate NVR is down** (its container is stopped) and Nextcloud is pending. pve-nuc is offline; r740 and r720 are healthy.",
                          ["get_infrastructure_summary", "list_service_monitors"])
        }
        return answer("I'm in demo mode, so I can only answer from sample data. Try asking about lights, doors, the temperature, your calendar or server health. Once your server is back and DAXMobile is paired, I'll answer from your real systems.")
    }

    private static func guest(_ vmid: Int, _ name: String, _ type: String, _ node: String, _ status: String,
                              _ cpu: Double, _ mem: Double, _ maxmem: Double) -> ProxmoxGuest {
        ProxmoxGuest(vmid: vmid, name: name, type: type, node: node, status: status,
                     cpu: cpu, mem: mem, maxmem: maxmem, uptime: status == "running" ? 3 * 86_400 : 0)
    }
}
