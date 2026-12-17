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

    /// The person being previewed with "View the app as" (nil: you, the owner).
    static var personID: String?

    static var tab: Int { UserDefaults.standard.integer(forKey: "DAXTab") }
    static var screen: String? { isScreenshotRun ? UserDefaults.standard.string(forKey: "DAXScreen") : nil }

    /// Proxmox reports binary sizes: a 128 GB server is 128 GiB of bytes.
    private static let gib = 1_073_741_824.0

    static let config = DAXServerConfig(baseURL: URL(string: "https://dax-gateway.tailnet.ts.net")!, token: "demo")

    static let health = GatewayHealth(status: "ok", version: "0.3.0", llm: true, proxmox: true, kuma: true, homeAssistant: true)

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
            DAXAlert(id: "s1", severity: "critical", title: "Unknown USB device on pve-r720",
                     message: "SanDisk Cruzer Blade (port 1-1.2). If this wasn't you, check pve-r720 now.",
                     source: "DAX Sentry", createdAt: Date().addingTimeInterval(-3 * 60), acknowledged: false,
                     sentry: .init(machineId: "r720", deviceId: "usb:0781:5567:4C530001")),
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

    static let sampleChat: [ChatMessage] = [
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

    private static var ownerConversations: [Conversation] {
        let now = Date()
        return [
            Conversation(messages: sampleChat, createdAt: now.addingTimeInterval(-3600), updatedAt: now.addingTimeInterval(-3500)),
            Conversation(messages: [
                ChatMessage(role: "user", content: "Is the garage door closed?", viaVoice: true),
                ChatMessage(role: "assistant", content: "Yes, the garage door is closed and the rack fan is running.", viaVoice: true),
                ChatMessage(role: "user", content: "Thanks. Lock the front door too.", viaVoice: true),
                ChatMessage(role: "assistant", content: "The front door is already locked.", viaVoice: true),
            ], createdAt: now.addingTimeInterval(-26 * 3600), updatedAt: now.addingTimeInterval(-26 * 3600)),
            Conversation(messages: [
                ChatMessage(role: "user", content: "How much space is left on the r740 root disk?"),
                ChatMessage(role: "assistant", content: "36 GB free of 94 GB (62% used)."),
            ], createdAt: now.addingTimeInterval(-3 * 86_400), updatedAt: now.addingTimeInterval(-3 * 86_400)),
        ]
    }

    // MARK: Inbox

    private static var ownerInbox: [InboxItem] {
        let now = Date()
        return [
            InboxItem(id: "b1", kind: "briefing", title: "Morning briefing",
                      body: """
                      ## Today
                      - **10:00** Call with the ISP about the fibre install
                      - **14:00** Dentist, Main St.

                      ## Home
                      - 3 lights are on and the **kitchen window is open**
                      - Inside: 21.4°, heating to 21.5°

                      ## Systems
                      - **Frigate NVR is down** (container stopped on pve-r740)
                      - Backups: 7 of 8 current, **win11-lab overdue (9 days)**
                      - UPS on utility power, 100% battery
                      - Certificates: all healthy, next renewal in 23 days

                      ## Lists
                      - **Groceries**: 4 items, plus 2 suggestions for you to approve
                      - **Hardware store**: 3 items for the rack re-cable
                      I'll remind you when you pass a store.
                      """,
                      createdAt: now.addingTimeInterval(-2 * 3600), read: false, sensitive: false, source: "DAX"),
            InboxItem(id: "p1", kind: "project", title: "Rack power upgrade: options ready",
                      body: """
                      I compared three UPS options for the rack.

                      - **Option A**: second 1500 VA unit for the R720. About 25 min runtime at current load.
                      - **Option B**: one 3000 VA rack UPS for both servers. About 18 min runtime, simpler monitoring.
                      - **Option C**: keep the current UPS and add an extended battery pack. About 40 min runtime.

                      I'd pick **B**: one unit to monitor, and NUT already supports it. Want me to draft a parts list?
                      """,
                      createdAt: now.addingTimeInterval(-5 * 3600), read: false, sensitive: false, source: "DAX"),
            InboxItem(id: "s1", kind: "security", title: "Visitor code for Saturday",
                      body: """
                      Here's the temporary door code for Sam's visit on Saturday:

                      ## 4 8 2 1

                      It works on the front door from 09:00 to 18:00 and expires automatically. *(Demo: not a real code.)*
                      """,
                      createdAt: now.addingTimeInterval(-26 * 3600), read: false, sensitive: true, source: "DAX"),
            InboxItem(id: "f1", kind: "file", title: "November backup report",
                      body: "Monthly summary of Proxmox backups: 240 archives, 2 overdue VMs, 1.8 TB used on the backup host.",
                      createdAt: now.addingTimeInterval(-3 * 86_400), read: true, sensitive: false, source: "DAX",
                      attachmentName: "Backup report - November.pdf"),
            InboxItem(id: "m1", kind: "message", title: "Garage door was left open",
                      body: "The garage door was open for 20 minutes after you left at 08:12. I closed it at 08:33 after you confirmed.",
                      createdAt: now.addingTimeInterval(-4 * 86_400), read: true, sensitive: false, source: "DAX"),
        ]
    }

    // MARK: Systems

    /// Sample links only. Your real ones are added in the app or served by your gateway.
    static let links: [QuickLink] = [
        QuickLink(name: "Nextcloud", subtitle: "Files, calendar, contacts", url: "https://cloud.example.home", symbol: "cloud.fill", group: "Applications & Services"),
        QuickLink(name: "Immich", subtitle: "Photo and video library", url: "https://photos.example.home", symbol: "photo.on.rectangle", group: "Applications & Services"),
        QuickLink(name: "Jellyfin", subtitle: "Media streaming", url: "https://media.example.home", symbol: "film.fill", group: "Applications & Services"),
        QuickLink(name: "Home Assistant", subtitle: "Home automation", url: "https://home.example.home", symbol: "house.fill", group: "Applications & Services"),
        QuickLink(name: "Frigate", subtitle: "Cameras and recordings", url: "https://cameras.example.home", symbol: "video.fill", group: "Applications & Services"),
        QuickLink(name: "Uptime Kuma", subtitle: "Service monitoring", url: "https://status.example.home", symbol: "chart.bar.fill", group: "Applications & Services"),
        QuickLink(name: "Snipe-IT", subtitle: "Asset management", url: "https://assets.example.home", symbol: "shippingbox.fill", group: "Applications & Services"),
        QuickLink(name: "Proxmox R720", subtitle: "Virtualization host", url: "https://r720.example.home", symbol: "server.rack", group: "Infrastructure & Network"),
        QuickLink(name: "Proxmox R740", subtitle: "Compute host", url: "https://r740.example.home", symbol: "server.rack", group: "Infrastructure & Network"),
        QuickLink(name: "Omada Controller", subtitle: "Network and Wi-Fi", url: "https://omada.example.home", symbol: "network", group: "Infrastructure & Network"),
        QuickLink(name: "iDRAC R720", subtitle: "Hardware management", url: "https://idrac720.example.home", symbol: "gearshape.2.fill", group: "Infrastructure & Network"),
        QuickLink(name: "iDRAC R740", subtitle: "Hardware management", url: "https://idrac740.example.home", symbol: "gearshape.2.fill", group: "Infrastructure & Network"),
        QuickLink(name: "Tailscale", subtitle: "VPN and devices", url: "https://login.tailscale.com/admin/machines", symbol: "lock.shield.fill", group: "Infrastructure & Network"),
        QuickLink(name: "Cloudflare", subtitle: "DNS and domains", url: "https://dash.cloudflare.com", symbol: "globe", group: "Infrastructure & Network"),
        QuickLink(name: "DAX Stream", subtitle: "Streaming endpoint", url: "https://stream.example.home", symbol: "tv.fill", group: "DAX Platform"),
        QuickLink(name: "DAX Certificate Authority", subtitle: "Internal CA", url: "https://ca.example.home", symbol: "lock.shield.fill", group: "DAX Platform"),
    ]

    static var ops: OpsResponse {
        let now = Date()
        return OpsResponse(
            ups: [
                UPSUnit(name: "Rack UPS (R740)", health: "online", battery: 100, load: 38, runtime: 1860, inputVoltage: 121, outputVoltage: 120),
                UPSUnit(name: "Rack UPS (R720)", health: "online", battery: 97, load: 22, runtime: 2700, inputVoltage: 121, outputVoltage: 120),
            ],
            backups: BackupSummary(total: 8, current: 7, overdue: 1, missing: 0, archiveCount: 240, thresholdDays: 7, vms: [
                BackupVM(vmid: 204, name: "win11-lab", status: "overdue", latestBackup: now.addingTimeInterval(-9 * 86_400), ageDays: 9, backupSize: 61e9, backupHost: "pve-r720"),
            ]),
            certificates: [
                CertificateInfo(name: "Nextcloud", hostname: "cloud.example.home", expires: now.addingTimeInterval(23 * 86_400), days: 23),
                CertificateInfo(name: "Home Assistant", hostname: "home.example.home", expires: now.addingTimeInterval(71 * 86_400), days: 71),
                CertificateInfo(name: "Jellyfin", hostname: "media.example.home", expires: now.addingTimeInterval(64 * 86_400), days: 64),
                CertificateInfo(name: "DAX gateway", hostname: "dax-gateway.tailnet.ts.net", expires: now.addingTimeInterval(80 * 86_400), days: 80),
            ],
            updated: now)
    }

    // MARK: Cameras

    static let cameras: [FrigateCamera] = [
        FrigateCamera(name: "front_door", label: "Front Door", online: true),
        FrigateCamera(name: "driveway", label: "Driveway", online: true),
        FrigateCamera(name: "backyard", label: "Backyard", online: true),
        FrigateCamera(name: "garage", label: "Garage", online: false),
    ]

    static var cameraEvents: [CameraEvent] {
        let now = Date()
        return [
            CameraEvent(id: "e1", camera: "front_door", label: "package", score: 0.91, startTime: now.addingTimeInterval(-25 * 60), hasSnapshot: false),
            CameraEvent(id: "e2", camera: "driveway", label: "car", score: 0.88, startTime: now.addingTimeInterval(-70 * 60), hasSnapshot: false),
            CameraEvent(id: "e3", camera: "front_door", label: "person", score: 0.94, startTime: now.addingTimeInterval(-72 * 60), hasSnapshot: false),
            CameraEvent(id: "e4", camera: "backyard", label: "dog", score: 0.79, startTime: now.addingTimeInterval(-3 * 3600), hasSnapshot: false),
        ]
    }

    // MARK: Lists

    private static var ownerLists: [DAXList] {
        let now = Date()
        return [
            DAXList(id: "groceries", title: "Groceries", icon: "cart.fill", createdBy: "DAX", place: .grocery, items: [
                ListItem(text: "Butter", addedBy: "DAX", reason: "Fridge camera: almost empty", suggested: true),
                ListItem(text: "Orange juice", addedBy: "DAX", reason: "Fridge camera: last carton opened yesterday", suggested: true),
                ListItem(text: "Milk", addedBy: "DAX", reason: "Fridge camera"),
                ListItem(text: "Eggs"),
                ListItem(text: "Coffee beans"),
                ListItem(text: "Paper towels", addedBy: "Alex"),
                ListItem(text: "Bread", done: true),
            ], updatedAt: now.addingTimeInterval(-40 * 60), ownerId: "owner", sharedWith: ["alex"]),
            DAXList(id: "hardware", title: "Hardware store", icon: "wrench.and.screwdriver.fill", createdBy: "DAX", place: .store, items: [
                ListItem(text: "Cat6 patch cables, 1 ft (×6)", addedBy: "DAX", reason: "For the rack re-cable"),
                ListItem(text: "Velcro cable ties", addedBy: "DAX"),
                ListItem(text: "M6 cage nuts (pack of 50)", addedBy: "DAX"),
            ], updatedAt: now.addingTimeInterval(-5 * 3600)),
            DAXList(id: "rack-upgrade", title: "Rack power upgrade", icon: "bolt.fill", createdBy: "DAX", items: [
                ListItem(text: "Measure current draw of both servers", done: true, addedBy: "DAX"),
                ListItem(text: "Pick UPS option (see Inbox)", addedBy: "DAX"),
                ListItem(text: "Order UPS and network card", addedBy: "DAX"),
                ListItem(text: "Schedule maintenance window", addedBy: "DAX"),
                ListItem(text: "Configure NUT shutdown on both hosts", addedBy: "DAX"),
            ], updatedAt: now.addingTimeInterval(-5 * 3600)),
            DAXList(id: "cabin", title: "Weekend at the cabin", icon: "bag.fill", createdBy: "DAX", items: [
                ListItem(text: "Warm jacket", addedBy: "DAX", reason: "Forecast: −18° on Saturday"),
                ListItem(text: "Phone charger and power bank", addedBy: "DAX"),
                ListItem(text: "Snacks for the drive"),
            ], updatedAt: now.addingTimeInterval(-26 * 3600)),
            DAXList(id: "gifts", title: "Gift ideas", icon: "gift.fill", createdBy: "You", items: [
                ListItem(text: "Headphones for Alex"),
                ListItem(text: "Board game"),
            ], updatedAt: now.addingTimeInterval(-3 * 86_400)),
        ]
    }

    // MARK: People

    static var people: [DAXUser] {
        let all = { (ids: [String]) -> [String: Bool] in Dictionary(uniqueKeysWithValues: ids.map { ($0, true) }) }
        return [
            DAXUser(id: "owner", firstName: "You", lastName: "", role: .owner, faceEnrolled: true, lastSeen: Date()),
            DAXUser(id: "alex", firstName: "Alex", lastName: "Morgan", role: .member, photoSource: nil, faceEnrolled: true,
                    permissions: all(["app.house", "app.cameras", "app.lists", "app.askdax", "app.inbox",
                                      "camera.front_door", "camera.driveway", "camera.backyard",
                                      "entity.lock.front_door", "entity.cover.garage_door",
                                      "area.living_room", "area.kitchen", "area.bedroom"]),
                    lastSeen: Date().addingTimeInterval(-3600)),
            DAXUser(id: "jordan", firstName: "Jordan", lastName: "Lee", role: .admin, faceEnrolled: false,
                    permissions: all(["app.house", "app.cameras", "app.lists", "app.askdax", "app.inbox", "app.systems",
                                      "camera.front_door", "camera.driveway", "camera.backyard", "camera.garage",
                                      "entity.lock.front_door", "entity.cover.garage_door",
                                      "area.living_room", "area.kitchen", "area.bedroom", "area.garage", "area.outside",
                                      "node.pve-r720", "node.pve-r740", "node.pve-nuc", "people.manage"])),
            DAXUser(id: "sam", firstName: "Sam", lastName: "Rivera", role: .guest, faceEnrolled: true,
                    permissions: ["entity.lock.front_door": true],
                    schedule: AccessSchedule(days: [7], startMinutes: 9 * 60, endMinutes: 18 * 60)),
            DAXUser(id: "taylor", firstName: "Taylor", lastName: "Kim", role: .member, active: false,
                    deletion: DAXUser.DeletionRequest(requestedAt: Date().addingTimeInterval(-20 * 86_400),
                                                      purgeAfter: Date().addingTimeInterval(160 * 86_400))),
        ]
    }

    static var backupStatus: BackupStatus {
        let last = BackupItem(name: "dax-gateway-demo.tar.gz", size: 184_320, createdAt: Calendar.current.date(
            bySettingHour: 3, minute: 15, second: 0, of: Date()) ?? Date())
        return BackupStatus(enabled: true, keep: 30, count: 30, last: last, lastError: nil)
    }

    static var devices: [SignedInDevice] {
        let now = Date()
        func d(_ id: String, _ user: String, _ person: String, _ name: String, _ added: Double, _ used: Double?) -> SignedInDevice {
            SignedInDevice(id: id, userId: user, name: name, createdAt: now.addingTimeInterval(-added * 86_400),
                           lastUsed: used.map { now.addingTimeInterval(-$0 * 60) }, person: person, thisDevice: false)
        }
        var mine = d("o1", "owner", "Owner", "Your iPhone", 90, 0)
        mine = SignedInDevice(id: mine.id, userId: mine.userId, name: mine.name, createdAt: mine.createdAt,
                              lastUsed: mine.lastUsed, person: mine.person, thisDevice: true)
        return [
            mine,
            d("o2", "owner", "Owner", "Your iPad", 20, 3 * 60),
            d("a1", "alex", "Alex Morgan", "Alex's iPhone", 30, 4),
            d("a2", "alex", "Alex Morgan", "Alex's iPad", 1, 26 * 60),
            d("j1", "jordan", "Jordan Lee", "Jordan's iPhone", 60, 300),
            d("s1", "sam", "Sam Rivera", "Sam's iPhone", 2, 40 * 60),
        ]
    }

    static var sentry: SentryOverview {
        let now = Date()
        func m(_ id: String, _ name: String, _ platform: String, _ count: Int, online: Bool = true, enforce: Bool = false) -> SentryMachine {
            SentryMachine(id: id, name: name, platform: platform, createdAt: now.addingTimeInterval(-30 * 86_400),
                          lastSeen: now.addingTimeInterval(online ? -40 : -3 * 3600), learning: false,
                          trustedCount: count, enforce: enforce, online: online)
        }
        func e(_ min: Double, _ machine: String, _ name: String, _ kind: String, _ action: String, _ id: String,
               _ desc: String, trusted: Bool) -> SentryEventItem {
            SentryEventItem(id: UUID().uuidString, machineId: machine, at: now.addingTimeInterval(-min * 60), kind: kind,
                            action: action, deviceId: id, description: desc, trusted: trusted, machine: name)
        }
        let stick = e(3, "r720", "pve-r720", "usb", "added", "usb:0781:5567:4C530001", "SanDisk Cruzer Blade (port 1-1.2)", trusted: false)
        return SentryOverview(
            machines: [m("r740", "pve-r740", "Linux 6.8.12-pve", 6, enforce: true), m("r720", "pve-r720", "Linux 6.8.12-pve", 5),
                       m("nuc", "pve-nuc", "Linux 6.8.12-pve", 3), m("laptop", "Work laptop", "Windows 10.0.26100", 9, online: false)],
            unknown: [stick],
            events: [stick,
                     e(95, "r740", "pve-r740", "net", "link_down", "net:eno2", "Cable on eno2 (1000 Mb/s)", trusted: true),
                     e(96, "r740", "pve-r740", "net", "link_up", "net:eno2", "Cable on eno2 (1000 Mb/s)", trusted: true),
                     e(26 * 60, "laptop", "Work laptop", "usb", "added", "usb:1050:0407:YK", "YubiKey 5 NFC", trusted: true)])
    }

    static var sentryDevices: [SentryDeviceDecision] {
        let now = Date()
        func d(_ machine: String, _ name: String, _ id: String, _ kind: String, _ desc: String, _ decision: String, _ note: String? = nil) -> SentryDeviceDecision {
            SentryDeviceDecision(machineId: machine, deviceId: id, kind: kind, description: desc, decision: decision, note: note,
                                 decidedAt: now.addingTimeInterval(-10 * 86_400), machine: name)
        }
        return [
            d("*", "All machines", "usb:0781:5581:DEAD", "usb", "SanDisk Ultra", "deny", "Found in the parking lot"),
            d("*", "All machines", "usb:1050:0407:YK", "usb", "YubiKey 5 NFC", "allow", "My security key"),
            d("r740", "pve-r740", "usb:413c:a001:port-1-1", "usb", "iDRAC virtual keyboard", "allow"),
            d("r740", "pve-r740", "net:eno1", "net", "Cable on eno1", "allow"),
            d("r740", "pve-r740", "net:eno2", "net", "Cable on eno2", "allow"),
            d("laptop", "Work laptop", "usb:046d:c52b:R1", "usb", "Logitech Unifying receiver", "allow"),
        ]
    }

        // MARK: Who's home & activity

    static var presence: [PresencePerson] {
        let now = Date()
        return [
            PresencePerson(id: "owner", firstName: "You", lastName: "", home: true, since: now.addingTimeInterval(-2 * 3600)),
            PresencePerson(id: "alex", firstName: "Alex", lastName: "Morgan", home: true, since: now.addingTimeInterval(-40 * 60)),
            PresencePerson(id: "jordan", firstName: "Jordan", lastName: "Lee", home: false, since: now.addingTimeInterval(-5 * 3600)),
            PresencePerson(id: "sam", firstName: "Sam", lastName: "Rivera", home: nil, since: nil),
        ]
    }

    static var activity: [ActivityEvent] {
        let now = Date()
        func e(_ minutes: Double, _ user: String, _ name: String, _ action: String, _ target: String, via: String = "app") -> ActivityEvent {
            ActivityEvent(id: UUID().uuidString, at: now.addingTimeInterval(-minutes * 60), userId: user, userName: name,
                          action: action, target: target, detail: nil, via: via)
        }
        return [
            e(6, "owner", "You", "Turned off", "Living Room Lamp", via: "DAX"),
            e(18, "alex", "Alex Morgan", "Unlocked", "Front Door"),
            e(40, "alex", "Alex Morgan", "Arrived home", "Home"),
            e(55, "owner", "You", "Rebooted", "LXC 204 on pve-r740"),
            e(80, "owner", "You", "Opened", "Garage Door", via: "DAX, confirmed"),
            e(130, "jordan", "Jordan Lee", "Acknowledged alert", "Backups NAS is down"),
            e(300, "jordan", "Jordan Lee", "Left home", "Home"),
            e(26 * 60, "owner", "You", "Created an invite for", "Sam Rivera"),
            e(26 * 60 + 5, "owner", "You", "Updated access for", "Sam Rivera"),
            e(27 * 60, "alex", "Alex Morgan", "Signed in on a new device", "Alex's iPad"),
        ]
    }

    // MARK: Routines

    /// The routines shown in a real (non-demo) install before the gateway provides its own.
    static let defaultRoutines: [Routine] = [
        Routine(id: "places", name: "Errands nearby", detail: "Your iPhone tells DAX when you pass a store it cares about. DAX decides whether to nudge you, using your lists and errands from your conversations.",
                trigger: "Passing a place DAX cares about", icon: "location.circle.fill", enabled: false, runsOnPhone: true),
    ]

    static var routines: [Routine] {
        let now = Date()
        return [
            Routine(id: "briefing", name: "Morning briefing", detail: "Sends a summary of your day, home and systems to the Inbox.",
                    trigger: "Every day at 07:00", icon: "sun.horizon.fill", enabled: true,
                    log: [RoutineRun(date: now.addingTimeInterval(-2 * 3600), summary: "Sent briefing: 2 events, 1 service down, 1 overdue backup")]),
            Routine(id: "leaving", name: "Leaving-home check", detail: "When you drive away, DAX checks doors, the garage and lights, and sends you a note if something's open. Changes still need your confirmation.",
                    trigger: "When you leave home", icon: "figure.walk.departure", enabled: true,
                    log: [RoutineRun(date: now.addingTimeInterval(-4 * 86_400), summary: "Garage door open: asked you, closed after confirmation")]),
            Routine(id: "places", name: "Errands nearby", detail: "Your iPhone tells DAX when you pass a store it cares about. DAX decides whether to nudge you, using your lists and errands from your conversations.",
                    trigger: "Passing a place DAX cares about", icon: "location.circle.fill", enabled: false, runsOnPhone: true),
            Routine(id: "lists", name: "List keeping", detail: "DAX creates and updates lists for you (groceries, projects, packing) and suggests items it notices you need. Suggestions wait for your approval.",
                    trigger: "Whenever DAX notices something", icon: "checklist", enabled: true,
                    log: [RoutineRun(date: now.addingTimeInterval(-26 * 3600), summary: "Made a packing list for the cabin weekend")]),
            Routine(id: "fridge", name: "Fridge restock suggestions", detail: "The kitchen camera watches what's taken out of the fridge and suggests items for your list. You approve each one.",
                    trigger: "Fridge camera sees an item running low", icon: "refrigerator.fill", enabled: true,
                    log: [RoutineRun(date: now.addingTimeInterval(-6 * 3600), summary: "Suggested butter and orange juice")]),
            Routine(id: "ups", name: "Power outage alert", detail: "Sends an urgent alert if a UPS switches to battery, with the remaining runtime.",
                    trigger: "UPS on battery", icon: "bolt.trianglebadge.exclamationmark.fill", enabled: true),
            Routine(id: "backups", name: "Backup watchdog", detail: "Checks every morning that each VM has a recent backup and tells you about overdue or missing ones.",
                    trigger: "Every day at 06:30", icon: "externaldrive.badge.checkmark", enabled: true,
                    log: [RoutineRun(date: now.addingTimeInterval(-3 * 3600), summary: "win11-lab overdue (9 days)")]),
        ]
    }

    // MARK: Per-person sample data (Settings › View the app as…)

    static func conversations(for person: String) -> [Conversation] {
        switch person {
        case "owner": return ownerConversations
        case "alex":
            return [Conversation(messages: [
                ChatMessage(role: "user", content: "What's on my calendar today?"),
                ChatMessage(role: "assistant", content: "Today you have **17:30** soccer practice at the community centre, and **19:00** dinner with Jordan."),
                ChatMessage(role: "user", content: "Add sports drinks to groceries"),
                ChatMessage(role: "assistant", content: "Added Sports drinks to **Groceries**.", toolsUsed: ["add_list_items"]),
            ], createdAt: Date().addingTimeInterval(-5400), updatedAt: Date().addingTimeInterval(-5400))]
        default: return []
        }
    }

    static func inbox(for person: String) -> [InboxItem] {
        let now = Date()
        switch person {
        case "owner": return ownerInbox
        case "alex":
            return [
                InboxItem(id: "ab1", kind: "briefing", title: "Morning briefing",
                          body: """
                          ## Today
                          - **17:30** Soccer practice, community centre
                          - **19:00** Dinner with Jordan

                          ## Home
                          - Inside: 21.4°
                          - The kitchen window is open

                          ## Lists
                          - **Groceries** (shared with you): 5 items
                          """,
                          createdAt: now.addingTimeInterval(-3 * 3600), read: false, sensitive: false, source: "DAX"),
                InboxItem(id: "am1", kind: "message", title: "Package at the front door",
                          body: "The front door camera saw a package delivered at 10:42. It's still there.",
                          createdAt: now.addingTimeInterval(-50 * 60), read: false, sensitive: false, source: "DAX"),
            ]
        case "sam":
            return [
                InboxItem(id: "sw1", kind: "message", title: "Welcome to DAXMobile",
                          body: "Hi Sam! You can open the **front door** from the House tab on Saturdays between 09:00 and 18:00.",
                          createdAt: now.addingTimeInterval(-2 * 86_400), read: true, sensitive: false, source: "DAX"),
                InboxItem(id: "ss1", kind: "security", title: "Your door code",
                          body: "## 4 8 2 1\n\nWorks on the front door on Saturday, 09:00–18:00. *(Demo: not a real code.)*",
                          createdAt: now.addingTimeInterval(-26 * 3600), read: false, sensitive: true, source: "DAX"),
            ]
        default: return []
        }
    }

    static func lists(for person: String) -> [DAXList] {
        let shared = ownerLists.filter { ($0.sharedWith ?? []).contains(person) }
        switch person {
        case "owner": return ownerLists
        case "alex":
            return shared.map { var l = $0; l.items.insert(ListItem(text: "Sports drinks", addedBy: "Alex"), at: 0); return l } + [
                DAXList(id: "alex-gifts", title: "Gift ideas", icon: "gift.fill", createdBy: "You",
                        items: [ListItem(text: "Book for Mum"), ListItem(text: "Concert tickets")],
                        updatedAt: Date().addingTimeInterval(-2 * 86_400), ownerId: "alex"),
            ]
        default: return shared
        }
    }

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
    static func reply(to text: String, person: String = "owner") -> ChatMessage {
        let q = text.lowercased()
        if person != "owner", q.contains("calendar") || q.contains("today") || q.contains("schedule") {
            return ChatMessage(role: "assistant", content: person == "alex"
                ? "Today you have **17:30** soccer practice at the community centre, and **19:00** dinner with Jordan."
                : "Your calendar is clear today. The front door code works for you on Saturday from 09:00 to 18:00.")
        }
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
        if q.contains("list") {
            return answer("You have 5 lists. **Groceries** has 4 items and 2 suggestions, **Hardware store** has 3. They're in Inbox › Lists. Say \"add milk to groceries\" to add something.", ["get_lists"])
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
