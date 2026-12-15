import SwiftUI

struct NodesView: View {
    @EnvironmentObject var app: DAXAppState
    @State private var segment = DemoMode.screen == "services" ? 1 : 0

    var body: some View {
        List {
            Picker("View", selection: $segment) {
                Text("Proxmox").tag(0)
                Text("Services").tag(1)
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)

            if let error = app.connectionError {
                ConnectionBanner(message: error).listRowBackground(Color.clear)
            }

            if segment == 0 {
                proxmoxSections
            } else {
                servicesSection
            }
        }
        .scrollContentBackground(.hidden)
        .background(DAXTheme.background.ignoresSafeArea())
        .navigationTitle("Nodes")
        .refreshable { await app.refresh() }
    }

    @ViewBuilder
    private var proxmoxSections: some View {
        if app.nodes.isEmpty {
            Text("No Proxmox data yet.").foregroundStyle(.secondary)
        }
        ForEach(app.nodes) { node in
            Section {
                NodeCard(node: node)
                ForEach(app.guests.filter { $0.node == node.name }) { guest in
                    GuestRow(guest: guest)
                }
            } header: {
                Text(node.name)
            }
        }
    }

    @ViewBuilder
    private var servicesSection: some View {
        if app.monitors.isEmpty {
            Text("No Uptime Kuma data yet.").foregroundStyle(.secondary)
        }
        ForEach(app.monitors) { monitor in
            MonitorRow(monitor: monitor)
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                .listRowBackground(Color.clear)
        }
    }
}

struct NodeCard: View {
    let node: ProxmoxNode

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Circle().fill(DAXTheme.color(forStatus: node.status)).frame(width: 10, height: 10)
                Text(node.isOnline ? "Online" : node.status.capitalized).font(.subheadline.bold())
                Spacer()
                if node.isOnline {
                    Text("Up \(formatUptime(node.uptime))").font(.caption).foregroundStyle(.secondary)
                }
            }
            if node.isOnline {
                UsageBar(label: "CPU", fraction: node.cpu, detail: "\(Int(node.cpu * 100))%")
                UsageBar(label: "Memory", fraction: node.memFraction,
                         detail: "\(formatBytes(node.memUsed)) / \(formatBytes(node.memTotal))")
                UsageBar(label: "Root disk", fraction: node.diskFraction,
                         detail: "\(formatBytes(node.diskUsed)) / \(formatBytes(node.diskTotal))")
            }
        }
        .padding(.vertical, 4)
    }
}

struct GuestRow: View {
    let guest: ProxmoxGuest

    var body: some View {
        HStack {
            Image(systemName: guest.type == "lxc" ? "shippingbox" : "desktopcomputer")
                .foregroundStyle(DAXTheme.color(forStatus: guest.status))
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(guest.name)
                Text("\(guest.type.uppercased()) \(guest.vmid)").font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            if guest.isRunning {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(Int(guest.cpu * 100))% CPU").font(.caption).monospacedDigit()
                    Text(formatBytes(guest.mem)).font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                }
            } else {
                Text(guest.status.capitalized).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct UsageBar: View {
    let label: String
    let fraction: Double
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label).font(.caption)
                Spacer()
                Text(detail).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            ProgressView(value: min(max(fraction, 0), 1))
                .tint(fraction > 0.9 ? .red : fraction > 0.75 ? .orange : DAXTheme.accent)
        }
    }
}

func formatBytes(_ bytes: Double) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory)
}

func formatUptime(_ seconds: Double) -> String {
    let s = Int(seconds)
    let days = s / 86_400, hours = (s % 86_400) / 3600, minutes = (s % 3600) / 60
    if days > 0 { return "\(days)d \(hours)h" }
    if hours > 0 { return "\(hours)h \(minutes)m" }
    return "\(minutes)m"
}
