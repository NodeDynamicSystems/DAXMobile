import SwiftUI

struct AlertsView: View {
    @EnvironmentObject var app: DAXAppState
    @State private var showAcknowledged = false

    private var visible: [DAXAlert] {
        showAcknowledged ? app.alerts : app.activeAlerts
    }

    var body: some View {
        List {
            Toggle("Show acknowledged", isOn: $showAcknowledged)
                .listRowBackground(Color.clear)

            if visible.isEmpty {
                ContentUnavailableView("All clear", systemImage: "checkmark.shield",
                                       description: Text("No alerts from Uptime Kuma or the gateway."))
                    .listRowBackground(Color.clear)
            }

            ForEach(visible) { alert in
                AlertRow(alert: alert)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    .listRowBackground(Color.clear)
                    .swipeActions {
                        if !alert.acknowledged {
                            Button("Acknowledge") { Task { await app.acknowledge(alert) } }
                                .tint(.green)
                        }
                    }
            }
        }
        .scrollContentBackground(.hidden)
        .background(DAXTheme.background.ignoresSafeArea())
        .navigationTitle("Alerts")
        .refreshable { await app.refresh() }
    }
}

struct AlertRow: View {
    let alert: DAXAlert

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(DAXTheme.color(forStatus: alert.severity))
                .font(.title3)
            VStack(alignment: .leading, spacing: 4) {
                Text(alert.title).font(.subheadline.bold())
                if !alert.message.isEmpty {
                    Text(alert.message).font(.caption).foregroundStyle(.secondary).lineLimit(4)
                }
                Text("\(alert.source) · \(alert.createdAt.formatted(.relative(presentation: .named)))")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            if alert.acknowledged {
                Image(systemName: "checkmark").foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(DAXTheme.card, in: RoundedRectangle(cornerRadius: 12))
        .opacity(alert.acknowledged ? 0.6 : 1)
    }

    private var icon: String {
        switch alert.severity {
        case "critical": return "exclamationmark.octagon.fill"
        case "warning": return "exclamationmark.triangle.fill"
        default: return "info.circle.fill"
        }
    }
}
