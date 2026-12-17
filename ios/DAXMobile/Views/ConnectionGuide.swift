import SwiftUI

/// How family and friends reach the gateway. The owner picks it once; invites then carry the
/// right setup steps, and the joining phone shows matching help if it can't connect.
enum ConnectionMethod: String, CaseIterable, Identifiable {
    case tailscale, wireguard, homeWiFi = "wifi", custom

    var id: String { rawValue }
    static let storedKey = "dax.connectionMethod"
    static let customKey = "dax.connectionCustomSteps"

    static var current: ConnectionMethod {
        ConnectionMethod(rawValue: UserDefaults.standard.string(forKey: storedKey) ?? "") ?? .tailscale
    }

    var title: String {
        switch self {
        case .tailscale: return "Tailscale"
        case .wireguard: return "WireGuard"
        case .homeWiFi: return "Home Wi-Fi only"
        case .custom: return "My own steps"
        }
    }

    var summary: String {
        switch self {
        case .tailscale: return "They install Tailscale and accept the DAX gateway you share with them. They don't get the rest of your network."
        case .wireguard: return "They install WireGuard and import a tunnel profile you give them (a QR code or file)."
        case .homeWiFi: return "Nothing to install. The app only works when they're on your home Wi-Fi."
        case .custom: return "Write the steps yourself."
        }
    }

    /// The steps between installing DAXMobile and opening the invite.
    var steps: [String] {
        switch self {
        case .tailscale:
            return ["Install Tailscale from the App Store and sign in.",
                    "Open the share invite for the DAX gateway and accept it.",
                    "Leave Tailscale switched on (it uses very little battery)."]
        case .wireguard:
            return ["Install WireGuard from the App Store.",
                    "Tap + › Create from QR code, and scan the tunnel code you were given.",
                    "Turn the tunnel on. Set On-Demand if you want it automatic."]
        case .homeWiFi:
            return ["Join the home Wi-Fi."]
        case .custom:
            return (UserDefaults.standard.string(forKey: Self.customKey) ?? "")
                .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
    }

    /// Shown on a joining phone that can't reach the gateway.
    var troubleshooting: String {
        switch self {
        case .tailscale: return "Open Tailscale and check it says Connected, then try again."
        case .wireguard: return "Open WireGuard and check the tunnel is on, then try again."
        case .homeWiFi: return "Make sure you're on the home Wi-Fi, then try again."
        case .custom: return "Check you've finished the setup steps you were sent, then try again."
        }
    }

    /// All steps for an invite, including installing the app and opening the invite.
    var allSteps: [String] {
        ["Install DAXMobile from the TestFlight invite."] + steps + ["Open this invite link, or scan its QR code with the Camera app."]
    }

    var shareMessage: String {
        "Here's your DAXMobile invite. To set it up:\n" +
            allSteps.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
    }
}

struct ConnectionMethodView: View {
    @AppStorage(ConnectionMethod.storedKey) private var method = ConnectionMethod.tailscale.rawValue
    @AppStorage(ConnectionMethod.customKey) private var customSteps = ""

    private var selected: ConnectionMethod { ConnectionMethod(rawValue: method) ?? .tailscale }

    var body: some View {
        Form {
            Section {
                Picker("Method", selection: $method) {
                    ForEach(ConnectionMethod.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } footer: {
                Text(selected.summary)
            }

            if selected == .custom {
                Section("Your steps, one per line") {
                    TextEditor(text: $customSteps).frame(minHeight: 120)
                }
            }

            Section("What invites will say") {
                ForEach(Array(selected.allSteps.enumerated()), id: \.offset) { index, step in
                    InviteStep(number: index + 1, text: step)
                }
            }
        }
        .navigationTitle("How people connect")
    }
}

struct InviteStep: View {
    let number: Int
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(number)").font(.caption.bold()).frame(width: 20, height: 20)
                .background(DAXTheme.accent.opacity(0.3), in: Circle())
            Text(text)
        }
    }
}
