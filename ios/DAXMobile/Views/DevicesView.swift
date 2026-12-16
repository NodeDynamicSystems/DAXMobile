import SwiftUI

struct SignedInDevice: Codable, Identifiable, Hashable {
    let id: String
    let userId: String
    let name: String
    let createdAt: Date
    let lastUsed: Date?
    let person: String
    let thisDevice: Bool
}

struct DevicesResponse: Decodable { let devices: [SignedInDevice] }

/// Every signed-in phone (owner and people managers) or just your own (everyone else),
/// with a way to sign one out.
struct DevicesView: View {
    @EnvironmentObject private var app: DAXAppState
    @State private var signingOut: SignedInDevice?
    @State private var message: String?

    private var groups: [(String, [SignedInDevice])] {
        Dictionary(grouping: app.devices, by: \.person).sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    var body: some View {
        List {
            if app.devices.isEmpty {
                ContentUnavailableView("No signed-in devices", systemImage: "iphone.slash",
                                       description: Text("Phones appear here once someone opens their invite."))
            }
            ForEach(groups, id: \.0) { person, devices in
                Section(app.canManagePeople || app.canEmergencySignout ? (person == "Owner" && app.actingAsOwner ? "You" : person) : "Your devices") {
                    ForEach(devices) { device in
                        HStack(spacing: 12) {
                            Image(systemName: device.name.localizedCaseInsensitiveContains("ipad") ? "ipad" : "iphone")
                                .font(.title3).foregroundStyle(DAXTheme.accent).frame(width: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(device.name)
                                    if device.thisDevice {
                                        Text("This device").font(.caption2.bold()).foregroundStyle(.green)
                                    }
                                }
                                Text(lastSeen(device)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if canSignOut(device) {
                                Button("Sign out") { signingOut = device }
                                    .font(.subheadline).buttonStyle(.bordered).tint(.red)
                            }
                        }
                    }
                }
            }
            Section {
            } footer: {
                Text(app.canManagePeople
                     ? "Signing a device out takes effect immediately; it needs a new invite to come back. Only the owner can sign out admins' devices. Lost your phone? Sign it out here from another device."
                     : "Sign out a phone you've lost or no longer use. It needs a new invite to come back.")
            }
        }
        .navigationTitle(app.canManagePeople ? "Signed-in devices" : "My devices")
        .refreshable { await app.loadDevices() }
        .task { await app.loadDevices() }
        .confirmationDialog(signingOut.map { "Sign out \($0.name)?" } ?? "",
                            isPresented: Binding(get: { signingOut != nil }, set: { if !$0 { signingOut = nil } }),
                            titleVisibility: .visible) {
            if let device = signingOut {
                Button("Sign out", role: .destructive) {
                    Task { message = await app.signOut(device) }
                }
            }
        } message: {
            if let device = signingOut {
                Text(device.thisDevice ? "This is the device you're using. You'll need a new invite to sign back in."
                     : "\(device.person) will need a new invite to use DAXMobile on it again.")
            }
        }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") {}
        }
    }

    private func canSignOut(_ device: SignedInDevice) -> Bool {
        if device.userId == app.currentPersonID || app.actingAsOwner { return true }
        if device.userId == "owner" { return app.canEmergencySignout }
        guard app.canManagePeople else { return false }
        let role = app.people.first { $0.id == device.userId }?.role
        return role != .admin && role != .owner
    }

    private func lastSeen(_ device: SignedInDevice) -> String {
        let added = "Signed in \(device.createdAt.formatted(date: .abbreviated, time: .omitted))"
        guard let used = device.lastUsed else { return added }
        return "Active \(used.formatted(.relative(presentation: .named))) · \(added)"
    }
}
