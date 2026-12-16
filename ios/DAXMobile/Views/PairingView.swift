import SwiftUI

struct PairingView: View {
    @EnvironmentObject var app: DAXAppState
    @State private var address = ""
    @State private var token = ""
    @State private var connecting = false
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                HStack {
                    Spacer()
                    DAXRing(size: 90)
                    Spacer()
                }
                .listRowBackground(Color.clear)
            }

            Section {
                TextField("dax-gateway.tailnet.ts.net", text: $address)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                SecureField("API token", text: $token)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("DAX gateway")
            } footer: {
                Text("Use the gateway's Tailscale name or address. Without a scheme, https:// is assumed; type http:// explicitly for a plain-HTTP address on your tailnet or LAN. The token is the DAX_API_TOKEN from the gateway's .env file and is stored only in this iPhone's Keychain.")
            }

            if let error {
                Section { Text(error).foregroundStyle(.red).font(.footnote) }
            }

            Section {
                Button {
                    Task { await connect() }
                } label: {
                    HStack {
                        Spacer()
                        if connecting { ProgressView() } else { Text("Pair with DAX").bold() }
                        Spacer()
                    }
                }
                .disabled(address.isEmpty || token.isEmpty || connecting)
            }

            Section {
                Button {
                    app.enterDemo()
                } label: {
                    HStack {
                        Spacer()
                        Label("Explore with sample data", systemImage: "sparkles.rectangle.stack")
                        Spacer()
                    }
                }
            } footer: {
                Text("Try every screen without a server. Nothing connects to your network; you can leave demo mode in Settings.")
            }
        }
        .navigationTitle("Pair device")
    }

    private func connect() async {
        connecting = true
        error = nil
        do {
            try await app.pair(address: address, token: token)
        } catch {
            self.error = "Couldn't connect: \(error.localizedDescription)"
        }
        connecting = false
    }
}
