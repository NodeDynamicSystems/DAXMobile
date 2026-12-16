import SwiftUI

struct PairingView: View {
    @EnvironmentObject var app: DAXAppState
    @State private var address = ""
    @State private var token = ""
    @State private var mode = 0          // 0: invite, 1: owner
    @State private var connecting = false
    @State private var error: String?
    @State private var via: ConnectionMethod?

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
                Picker("Sign in", selection: $mode) {
                    Text("I have an invite").tag(0)
                    Text("I'm the owner").tag(1)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
            }

            Section {
                TextField("dax-gateway.tailnet.ts.net", text: $address)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                if mode == 0 {
                    TextField("Invite code", text: $token)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                } else {
                    SecureField("API token", text: $token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            } header: {
                Text("DAX gateway")
            } footer: {
                Text(mode == 0
                     ? "Open the invite link you were sent, or scan its QR code with the Camera app, and this fills in by itself. You'll only see what the owner allowed."
                     : "Use the gateway's Tailscale name or address. The token is the DAX_API_TOKEN from the gateway's .env file and is stored only in this iPhone's Keychain.")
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
                        if connecting { ProgressView() } else { Text(mode == 0 ? "Join" : "Pair with DAX").bold() }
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
        .onAppear(perform: fillFromLink)
        .onChange(of: app.pendingJoin) { _, _ in fillFromLink() }
    }

    /// A daxmobile://join link fills in the form and joins straight away.
    private func fillFromLink() {
        guard let join = app.pendingJoin else { return }
        app.pendingJoin = nil
        mode = 0
        via = join.via.flatMap(ConnectionMethod.init(rawValue:))
        address = join.server
        token = join.code
        Task { await connect() }
    }

    private func connect() async {
        connecting = true
        error = nil
        do {
            if mode == 0 {
                try await app.join(address: address, code: token)
            } else {
                try await app.pair(address: address, token: token)
            }
        } catch {
            var message = "Couldn't connect: \(error.localizedDescription)"
            if mode == 0, let via, (error as? URLError) != nil { message += "\n\n" + via.troubleshooting }
            self.error = message
        }
        connecting = false
    }
}
