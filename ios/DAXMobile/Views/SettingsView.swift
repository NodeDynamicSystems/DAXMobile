import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var app: DAXAppState
    @AppStorage(ContextProvider.shareLocationKey) private var shareLocation = true
    @AppStorage(ContextProvider.shareCalendarKey) private var shareCalendar = true
    @State private var confirmUnlink = false

    var body: some View {
        Form {
            if DemoMode.isOn {
                Section {
                    Button("Leave demo mode") { app.exitDemo() }
                } header: {
                    Text("Demo mode")
                } footer: {
                    Text("You're seeing sample data. Leave demo mode to pair with your DAX gateway once your server is back online.")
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

            Section("Household") {
                NavigationLink { PeopleView() } label: {
                    Label("People & Access", systemImage: "person.2.fill")
                }
                NavigationLink { RoutinesView() } label: {
                    Label("Routines", systemImage: "sparkles")
                }
            }

            Section("Privacy") {
                NavigationLink("Permissions & Privacy") {
                    DeviceDataAccessView(permissions: app.permissions)
                }
            }

            Section {
                Button("Lock now") { app.lock() }
                if !DemoMode.isOn {
                    Button("Unpair this device", role: .destructive) { confirmUnlink = true }
                }
            }

            Section {
                LabeledContent("App version", value: appVersion)
            } footer: {
                Text("Node Dynamic Systems Ltd.")
            }
        }
        .navigationTitle("Settings")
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
