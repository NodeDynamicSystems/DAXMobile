import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var app: DAXAppState
    @State private var confirmDeletion = false
    @State private var deletionMessage: String?
    @AppStorage(ContextProvider.shareLocationKey) private var shareLocation = true
    @AppStorage(ContextProvider.shareCalendarKey) private var shareCalendar = true
    @State private var confirmUnlink = false

    var body: some View {
        Form {
            if DemoMode.isOn {
                Section {
                    Picker("View the app as", selection: Binding(
                        get: { app.viewAs?.id ?? "" },
                        set: { id in app.viewAs = id.isEmpty ? nil : app.people.first { $0.id == id } })) {
                        Text("Me (owner)").tag("")
                        ForEach(app.people.filter { $0.role != .owner }) { Text("\($0.fullName) · \($0.role.title)").tag($0.id) }
                    }
                    Button("Leave demo mode") { app.exitDemo() }
                } header: {
                    Text("Demo mode")
                } footer: {
                    Text("Preview exactly what a family member or guest would see with their permissions. Leave demo mode to pair with your DAX gateway once your server is back online.")
                }
            }

            if let user = app.me, !app.isOwner, !DemoMode.isOn {
                Section("Signed in as") {
                    HStack(spacing: 12) {
                        Avatar(user: user, size: 44)
                        VStack(alignment: .leading) {
                            Text(user.fullName).font(.headline)
                            Text(user.role.title).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if !app.withinSchedule {
                        Label("Doors are outside your schedule right now.", systemImage: "clock")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
            }

            Section("Gateway") {
                LabeledContent("Address", value: app.config?.baseURL.absoluteString ?? "–")
                LabeledContent("Version", value: app.gatewayHealth?.version ?? "–")
                if let last = app.lastRefresh {
                    LabeledContent("Last refresh", value: last.formatted(date: .omitted, time: .standard))
                }
            }

            Section {
                Toggle("Share location", isOn: $shareLocation)
                Toggle("Share calendar & reminders", isOn: $shareCalendar)
            } header: {
                Text("Context for Ask DAX")
            } footer: {
                Text("When on, each question includes your current location and the next three days of events and open reminders, sent only to your gateway.")
            }

            Section {
                HomePresenceRows(presence: app.homePresence)
                NavigationLink { DevicesView() } label: {
                    Label(app.canManagePeople ? "Signed-in devices" : "My devices", systemImage: "iphone.gen3")
                }
                NavigationLink { ActivityView() } label: {
                    Label(app.isOwner && app.viewAs == nil ? "Activity" : "My activity", systemImage: "clock.arrow.circlepath")
                }
            } header: {
                Text("Home & activity")
            } footer: {
                Text("Uses one area about 150 m around home. Your phone only reports arriving and leaving, never where you are. Needs location set to Always.")
            }

            if app.canManagePeople {
            Section("Household") {
                NavigationLink { PeopleView() } label: {
                    Label("People & Access", systemImage: "person.2.fill")
                }
                if app.actingAsOwner {
                    NavigationLink { RoutinesView() } label: {
                        Label("Routines", systemImage: "sparkles")
                    }
                }
            }
            }

            Section("Privacy") {
                NavigationLink("Permissions & Privacy") {
                    DeviceDataAccessView(permissions: app.permissions)
                }
            }

            if !(app.isOwner && app.viewAs == nil) {
                Section {
                    Button("Delete my data", role: .destructive) { confirmDeletion = true }
                    if let deletionMessage { Text(deletionMessage).font(.footnote).foregroundStyle(.secondary) }
                } footer: {
                    Text("Ends your access on every device straight away. Your inbox, lists and reminders are deleted from the owner's server after 180 days. The owner may keep some records longer where the law requires it.")
                }
            }

            Section {
                Button("Lock now") { app.lock() }
                if !DemoMode.isOn {
                    Button(app.isOwner ? "Unpair this device" : "Sign out", role: .destructive) { confirmUnlink = true }
                }
            }

            Section {
                LabeledContent("App version", value: appVersion)
            } footer: {
                Text("Node Dynamic Systems Ltd.")
            }
        }
        .navigationTitle("Settings")
        .confirmationDialog("Delete your data?", isPresented: $confirmDeletion, titleVisibility: .visible) {
            Button("Delete my data", role: .destructive) {
                Task { deletionMessage = await app.requestMyDeletion() }
            }
        } message: {
            Text("You'll be signed out on every device and need a new invite to come back.")
        }
        .confirmationDialog("Unpair from the gateway?", isPresented: $confirmUnlink, titleVisibility: .visible) {
            Button("Unpair", role: .destructive) { app.unlink() }
        } message: {
            Text("The token is removed from this iPhone. You'll need it again to pair.")
        }
    }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
}

private struct HomePresenceRows: View {
    @ObservedObject var presence: HomePresence

    var body: some View {
        Toggle("Tell DAX when I'm home", isOn: Binding(get: { presence.enabled }, set: { presence.setEnabled($0) }))
        if presence.enabled {
            Button("Set home to where I am now") { presence.setHomeHere() }
        }
        if let error = presence.lastError {
            Text(error).font(.footnote).foregroundStyle(.orange)
        }
    }
}
