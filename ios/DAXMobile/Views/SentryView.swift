import SwiftUI

// MARK: - Models

struct SentryMachine: Codable, Identifiable, Hashable {
    let id: String
    var name: String
    var platform: String?
    var createdAt: Date
    var lastSeen: Date?
    var learning: Bool
    var trustedCount: Int
    var enforce: Bool
    var online: Bool
}

struct SentryEventItem: Codable, Identifiable, Hashable {
    let id: String
    let machineId: String
    let at: Date
    let kind: String
    let action: String
    let deviceId: String
    let description: String?
    let trusted: Bool
    let machine: String?

    var title: String { (description?.isEmpty == false ? description : nil) ?? deviceId }
    var symbol: String { kind == "usb" ? "cable.connector" : "network" }
    var verb: String {
        switch action {
        case "added": return "Plugged in"
        case "removed": return "Unplugged"
        case "link_up": return "Cable connected"
        default: return "Cable disconnected"
        }
    }
}

struct SentryOverview: Decodable {
    let machines: [SentryMachine]
    let unknown: [SentryEventItem]
    let events: [SentryEventItem]
}

struct SentryDeviceDecision: Codable, Identifiable, Hashable {
    let machineId: String
    let deviceId: String
    let kind: String
    let description: String?
    let decision: String
    let note: String?
    let decidedAt: Date
    let machine: String?

    var id: String { machineId + "|" + deviceId }
    var allowed: Bool { decision == "allow" }
    var title: String { (description?.isEmpty == false ? description : nil) ?? deviceId }
}

struct SentryDevicesResponse: Decodable { let devices: [SentryDeviceDecision] }
struct SentryEnrollResponse: Decodable { let machine: SentryMachine; let key: String }

// MARK: - Systems › Sentry

struct SentrySection: View {
    @EnvironmentObject private var app: DAXAppState
    @State private var deciding: SentryEventItem?
    @State private var adding = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let overview = app.sentry {
                if !overview.unknown.isEmpty {
                    SectionHeader("Needs your decision")
                    ForEach(overview.unknown) { event in
                        Button { deciding = event } label: { UnknownDeviceCard(event: event) }
                            .buttonStyle(.plain)
                    }
                }

                SectionHeader("Machines")
                if overview.machines.isEmpty {
                    Text("No machines yet. Add your servers and laptops, then install the Sentry agent on each one.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                ForEach(overview.machines) { machine in
                    NavigationLink { SentryMachineView(machineID: machine.id) } label: { SentryMachineRow(machine: machine) }
                        .buttonStyle(.plain)
                }
                HStack {
                    if app.actingAsOwner {
                        Button { adding = true } label: { Label("Add machine", systemImage: "plus") }
                    }
                    Spacer()
                    NavigationLink { SentryDatabaseView() } label: { Label("Device database", systemImage: "list.bullet.rectangle") }
                }
                .font(.subheadline)

                if !overview.events.isEmpty {
                    SectionHeader("Recent")
                    VStack(spacing: 0) {
                        ForEach(overview.events.prefix(15)) { event in
                            SentryEventRow(event: event).padding(.horizontal, 12).padding(.vertical, 8)
                            Divider().padding(.leading, 44)
                        }
                    }
                    .background(DAXTheme.card, in: RoundedRectangle(cornerRadius: 16))
                }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .task { await app.loadSentry() }
        .sheet(item: $deciding) { event in
            NavigationStack { SentryDecisionView(event: event) }.presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $adding) {
            NavigationStack { SentryAddMachineView() }
        }
    }
}

private struct UnknownDeviceCard: View {
    let event: SentryEventItem

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: event.symbol).font(.title2).foregroundStyle(.red).frame(width: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(event.title).font(.subheadline.weight(.semibold))
                Text("\(event.verb) on \(event.machine ?? "a machine") · \(event.at.formatted(.relative(presentation: .named)))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text("Decide").font(.caption.bold()).padding(.horizontal, 10).padding(.vertical, 5)
                .background(Color.red.opacity(0.2), in: Capsule())
        }
        .padding()
        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.red.opacity(0.35)))
    }
}

private struct SentryMachineRow: View {
    let machine: SentryMachine

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: (machine.platform ?? "").hasPrefix("Windows") ? "laptopcomputer" : "server.rack")
                .font(.title3).foregroundStyle(DAXTheme.accent).frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(machine.name).font(.subheadline.weight(.semibold))
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if machine.enforce {
                Image(systemName: "hand.raised.fill").foregroundStyle(.orange).accessibilityLabel("Blocking on")
            }
            Circle().fill(machine.lastSeen == nil ? .gray : machine.online ? .green : .red).frame(width: 10, height: 10)
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        .padding()
        .background(DAXTheme.card, in: RoundedRectangle(cornerRadius: 16))
    }

    private var status: String {
        guard let seen = machine.lastSeen else { return "Waiting for its agent to report" }
        let state = machine.online ? "Watching" : "Not reporting since \(seen.formatted(date: .omitted, time: .shortened))"
        return machine.learning ? "Learning · \(state)" : "\(state) · \(machine.trustedCount) approved"
    }
}

struct SentryEventRow: View {
    let event: SentryEventItem

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: event.symbol).foregroundStyle(event.trusted ? Color.secondary : Color.red).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(event.title).font(.subheadline)
                Text("\(event.verb) · \(event.machine ?? "") · \(event.at.formatted(date: .omitted, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !event.trusted { Text("Unknown").font(.caption2.bold()).foregroundStyle(.red) }
        }
    }
}

// MARK: - Deciding about a device

struct SentryDecisionView: View {
    @EnvironmentObject private var app: DAXAppState
    @Environment(\.dismiss) private var dismiss
    let event: SentryEventItem
    @State private var everywhere = false
    @State private var note = ""
    @State private var working = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Device", value: event.title)
                LabeledContent("Where", value: event.machine ?? "")
                LabeledContent("When", value: event.at.formatted(date: .abbreviated, time: .shortened))
                LabeledContent("ID", value: event.deviceId).font(.caption)
            }
            if app.actingAsOwner {
                Section {
                    Toggle("Apply to all machines", isOn: $everywhere)
                    TextField("Note (optional), e.g. my backup drive", text: $note)
                } footer: {
                    Text(event.kind == "usb"
                         ? "It's switched off until you decide. Approve: it switches on within a few seconds and won't alert again. Deny: it stays off, and alerts every time it's plugged in."
                         : "Approve: no more alerts for this cable. Deny: it alerts every time it's connected.")
                }
                Section {
                    Button { decide("allow") } label: { Label("Approve", systemImage: "checkmark.shield.fill") }
                    Button(role: .destructive) { decide("deny") } label: { Label("Deny", systemImage: "xmark.shield.fill") }
                }
                .disabled(working)
            } else {
                Section { Text("Only the owner can approve or deny devices.").foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(event.kind == "usb" ? "USB device" : "Network cable")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
    }

    private func decide(_ decision: String) {
        working = true
        Task {
            if await app.decideSentryDevice(machineID: everywhere ? "*" : event.machineId, deviceID: event.deviceId,
                                            kind: event.kind, description: event.description, decision: decision,
                                            note: note) {
                dismiss()
            }
            working = false
        }
    }
}

// MARK: - Device database

struct SentryDatabaseView: View {
    @EnvironmentObject private var app: DAXAppState
    @State private var filter = 0

    private var shown: [SentryDeviceDecision] {
        app.sentryDevices.filter { filter == 0 || (filter == 1 ? $0.allowed : !$0.allowed) }
    }

    var body: some View {
        List {
            Picker("Show", selection: $filter) {
                Text("All").tag(0)
                Text("Approved").tag(1)
                Text("Denied").tag(2)
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)

            if shown.isEmpty {
                ContentUnavailableView("Nothing here yet", systemImage: "list.bullet.rectangle",
                                       description: Text("Devices you approve or deny, and ones learned from each machine, show here."))
            }
            ForEach(shown) { device in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: device.allowed ? "checkmark.shield.fill" : "xmark.shield.fill")
                        .foregroundStyle(device.allowed ? .green : .red).frame(width: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(device.title)
                        Text("\(device.kind == "usb" ? "USB" : "Network") · \(device.machine ?? "")")
                            .font(.caption).foregroundStyle(.secondary)
                        if let note = device.note { Text(note).font(.caption).foregroundStyle(.secondary).italic() }
                    }
                }
                .swipeActions {
                    if app.actingAsOwner {
                        Button("Forget", role: .destructive) { Task { await app.forgetSentryDevice(device) } }
                        Button(device.allowed ? "Deny" : "Approve") {
                            Task {
                                _ = await app.decideSentryDevice(machineID: device.machineId, deviceID: device.deviceId,
                                                                 kind: device.kind, description: device.description,
                                                                 decision: device.allowed ? "deny" : "allow", note: device.note ?? "")
                            }
                        }
                        .tint(device.allowed ? .red : .green)
                    }
                }
            }
        }
        .navigationTitle("Device database")
        .refreshable { await app.loadSentryDevices() }
        .task { await app.loadSentryDevices() }
    }
}

// MARK: - One machine

struct SentryMachineView: View {
    @EnvironmentObject private var app: DAXAppState
    @Environment(\.dismiss) private var dismiss
    let machineID: String
    @State private var confirmRemove = false

    private var machine: SentryMachine? { app.sentry?.machines.first { $0.id == machineID } }

    var body: some View {
        Form {
            if let machine {
                Section {
                    LabeledContent("Status", value: machine.online ? "Watching" : machine.lastSeen == nil ? "Waiting for agent" : "Not reporting")
                    if let seen = machine.lastSeen {
                        LabeledContent("Last report", value: seen.formatted(.relative(presentation: .named)))
                    }
                    if let platform = machine.platform { LabeledContent("System", value: platform) }
                    LabeledContent("Approved devices", value: "\(machine.trustedCount)")
                }
                if app.actingAsOwner {
                    Section {
                        Toggle("Learning", isOn: Binding(get: { machine.learning },
                                                         set: { on in Task { await app.setSentry(machine, learning: on) } }))
                    } footer: {
                        Text("Approves everything connected at the next report, then turns itself off. Use after adding hardware on purpose. Denied devices are never approved.")
                    }
                    Section {
                        Toggle("Keep new USB off until approved", isOn: Binding(get: { machine.enforce },
                                                                  set: { on in Task { await app.setSentry(machine, enforce: on) } }))
                    } footer: {
                        Text("On by default. A USB device you haven't approved stays off until you approve it from your phone; denied devices always stay off. Turn this off only if you need to plug something in and can't reach your phone.")
                    }
                    Section {
                        Button("Remove machine", role: .destructive) { confirmRemove = true }
                    }
                }
                let events = app.sentry?.events.filter { $0.machineId == machineID } ?? []
                if !events.isEmpty {
                    Section("Recent") {
                        ForEach(events) { SentryEventRow(event: $0) }
                    }
                }
            }
        }
        .navigationTitle(machine?.name ?? "Machine")
        .confirmationDialog("Remove \(machine?.name ?? "this machine")?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                Task {
                    if let machine, await app.removeSentryMachine(machine) { dismiss() }
                }
            }
        } message: {
            Text("Its agent's key stops working. Uninstall the agent from the machine too.")
        }
    }
}

// MARK: - Adding a machine

struct SentryAddMachineView: View {
    @EnvironmentObject private var app: DAXAppState
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var result: SentryEnrollResponse?
    @State private var error: String?

    var body: some View {
        Form {
            if let result {
                Section {
                    Text(result.key).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                    Button("Copy key") { UIPasteboard.general.string = result.key }
                } header: {
                    Text("Agent key for \(result.machine.name)")
                } footer: {
                    Text("Shown only once. It lets the agent report, nothing else.")
                }
                Section("Install on Linux / Proxmox (as root)") {
                    Text("sh install-linux.sh \(app.gatewayAddress) \(result.key)")
                        .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }
                Section("Install on Windows (PowerShell as Administrator)") {
                    Text(".\\install-windows.ps1 -Gateway \(app.gatewayAddress) -Key \(result.key)")
                        .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }
                Section {
                } footer: {
                    Text("The installers are in the sentry folder of the DAXMobile repository. The first report approves what's connected now; after that, anything new alerts you.")
                }
            } else {
                Section {
                    TextField("Name, e.g. R740 or Work laptop", text: $name)
                } footer: {
                    Text("Each server, computer or laptop gets its own agent key.")
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
        }
        .navigationTitle("Add machine")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button(result == nil ? "Cancel" : "Done") { dismiss() } }
            if result == nil {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        Task {
                            do { result = try await app.enrollSentryMachine(name) } catch { self.error = error.localizedDescription }
                        }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}
