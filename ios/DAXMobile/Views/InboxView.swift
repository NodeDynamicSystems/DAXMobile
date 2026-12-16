import SwiftUI

/// Something DAX sent you: a briefing, a message, a project update, a file, or a sensitive note.
struct InboxItem: Codable, Identifiable, Hashable {
    let id: String
    let kind: String            // briefing | message | project | file | security
    let title: String
    let body: String            // Markdown
    let createdAt: Date
    var read: Bool
    let sensitive: Bool
    let source: String
    var link: String? = nil
    var attachmentName: String? = nil

    var icon: String {
        switch kind {
        case "briefing": return "sun.horizon.fill"
        case "project": return "hammer.fill"
        case "file": return "doc.richtext.fill"
        case "security": return "lock.shield.fill"
        default: return "bubble.left.fill"
        }
    }
}

struct InboxResponse: Decodable {
    let items: [InboxItem]
}

/// Everything DAX makes for you: messages, lists and alerts.
struct InboxView: View {
    @EnvironmentObject var app: DAXAppState
    @State private var segment = DemoMode.screen == "lists" || DemoMode.screen == "list" ? 1 : DemoMode.screen == "alerts" ? 2 : 0

    var body: some View {
        VStack(spacing: 0) {
            Picker("Show", selection: $segment) {
                Text("Messages").tag(0)
                if app.can("app.lists") { Text("Lists").tag(1) }
                if app.can("app.systems") { Text("Alerts").tag(2) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.bottom, 6)

            switch segment {
            case 0: messages
            case 1: ListsOverview()
            default: alertsList
            }
        }
        .background(DAXTheme.background.ignoresSafeArea())
        .navigationTitle("Inbox")
        .navigationDestination(for: InboxItem.self) { InboxDetailView(item: $0) }
        .navigationDestination(for: ListRoute.self) { ListDetailView(listID: $0.id) }
        .refreshable { await app.refresh() }
    }

    private var messages: some View {
        List {
            if app.inbox.isEmpty {
                ContentUnavailableView("All caught up", systemImage: "tray",
                                       description: Text("Briefings, messages and anything DAX sends you appear here."))
                    .listRowBackground(Color.clear)
            }
            ForEach(app.inbox.sorted { $0.createdAt > $1.createdAt }) { item in
                NavigationLink(value: item) { InboxRow(item: item, revealed: app.revealedSensitive.contains(item.id)) }
                    .swipeActions(edge: .trailing) {
                        Button("Delete", role: .destructive) { Task { await app.deleteInbox(item) } }
                    }
                    .swipeActions(edge: .leading) {
                        Button(item.read ? "Unread" : "Read") { Task { await app.setRead(item, !item.read) } }
                            .tint(DAXTheme.accent)
                    }
            }
        }
        .scrollContentBackground(.hidden)
    }

    private var alertsList: some View {
        List {
            if app.alerts.isEmpty {
                ContentUnavailableView("All clear", systemImage: "checkmark.shield",
                                       description: Text("No alerts from Uptime Kuma or the gateway."))
                    .listRowBackground(Color.clear)
            }
            ForEach(app.alerts.sorted { $0.createdAt > $1.createdAt }) { alert in
                AlertRow(alert: alert)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    .listRowBackground(Color.clear)
                    .swipeActions {
                        if !alert.acknowledged {
                            Button("Acknowledge") { Task { await app.acknowledge(alert) } }.tint(.green)
                        }
                    }
            }
        }
        .scrollContentBackground(.hidden)
    }
}

struct InboxRow: View {
    let item: InboxItem
    let revealed: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: item.icon)
                    .font(.title3)
                    .foregroundStyle(item.sensitive ? .orange : DAXTheme.accent)
                    .frame(width: 30)
                if !item.read {
                    Circle().fill(DAXTheme.accent).frame(width: 8, height: 8).offset(x: 4, y: -2)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(item.title).font(.subheadline.weight(item.read ? .regular : .semibold)).lineLimit(1)
                    Spacer()
                    Text(item.createdAt.formatted(.relative(presentation: .named)))
                        .font(.caption2).foregroundStyle(.secondary)
                }
                if item.sensitive && !revealed {
                    Label("Sensitive. Face ID to view", systemImage: "lock.fill")
                        .font(.caption).foregroundStyle(.orange)
                } else {
                    Text(MarkdownText.plain(item.body)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Text(item.source).font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 4)
    }
}

struct InboxDetailView: View {
    @EnvironmentObject var app: DAXAppState
    let item: InboxItem
    @State private var unlocking = false

    private var hidden: Bool { item.sensitive && !app.revealedSensitive.contains(item.id) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    Image(systemName: item.icon).font(.title).foregroundStyle(item.sensitive ? .orange : DAXTheme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).font(.title3.bold())
                        Text("\(item.source) · \(item.createdAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                if hidden {
                    VStack(spacing: 14) {
                        Image(systemName: "lock.shield.fill").font(.system(size: 44)).foregroundStyle(.orange)
                        Text("DAX marked this as sensitive.").font(.subheadline)
                        Button {
                            Task { await unlock() }
                        } label: {
                            Label("Unlock with \(BiometricAuth.biometryName)", systemImage: "faceid")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
                    .background(DAXTheme.card, in: RoundedRectangle(cornerRadius: 16))
                } else {
                    MarkdownText(item.body)
                        .textSelection(.enabled)
                    if let name = item.attachmentName {
                        Label(name, systemImage: "paperclip")
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(DAXTheme.card, in: RoundedRectangle(cornerRadius: 12))
                    }
                    if let link = item.link, let url = URL(string: link) {
                        Link(destination: url) { Label("Open link", systemImage: "arrow.up.right.square") }
                    }
                    Button {
                        app.discuss(item)
                    } label: {
                        Label("Discuss with DAX", systemImage: "bubble.left.and.text.bubble.right")
                    }
                    .buttonStyle(.bordered)
                    .padding(.top, 8)
                }
            }
            .padding()
        }
        .background(DAXTheme.background.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if !item.read { await app.setRead(item, true) }
        }
    }

    private func unlock() async {
        if case .success = await BiometricAuth.authenticate(reason: "View \(item.title)") {
            app.revealedSensitive.insert(item.id)
        }
    }
}

/// Renders paragraphs, bullet lists and headings from simple Markdown.
struct MarkdownText: View {
    let source: String
    init(_ source: String) { self.source = source }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(source.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty {
                    Spacer().frame(height: 2)
                } else if trimmed.hasPrefix("## ") || trimmed.hasPrefix("# ") {
                    Text(LocalizedStringKey(String(trimmed.drop { $0 == "#" }).trimmingCharacters(in: .whitespaces)))
                        .font(.headline).padding(.top, 6)
                } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").foregroundStyle(DAXTheme.accent)
                        Text(LocalizedStringKey(String(trimmed.dropFirst(2))))
                    }
                } else {
                    Text(LocalizedStringKey(trimmed))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Plain text for previews.
    static func plain(_ markdown: String) -> String {
        markdown.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "## ", with: "")
            .replacingOccurrences(of: "# ", with: "")
            .replacingOccurrences(of: "\n- ", with: " · ")
            .replacingOccurrences(of: "\n", with: " ")
    }
}
