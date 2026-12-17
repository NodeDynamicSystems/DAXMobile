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
    @State private var deciding: SentryEventItem?
    @State private var showAcknowledged = false

    private var unreadMessages: [InboxItem] { app.inbox.filter { !$0.read }.sorted { $0.createdAt > $1.createdAt } }
    private var readMessages: [InboxItem] { app.inbox.filter { $0.read }.sorted { $0.createdAt > $1.createdAt } }
    private var listSuggestions: Int { app.lists.reduce(0) { $0 + $1.suggestions.count } }
    private var acknowledgedAlerts: [DAXAlert] { app.alerts.filter(\.acknowledged).sorted { $0.createdAt > $1.createdAt } }

    var body: some View {
        VStack(spacing: 0) {
            BadgedSegments(selection: $segment, segments: segments)
                .padding(.horizontal)
                .padding(.bottom, 8)

            switch segment {
            case 0: messages
            case 1: ListsOverview()
            default: alertsList
            }
        }
        .background(DAXTheme.background.ignoresSafeArea())
        .navigationTitle("Inbox")
        .toolbar {
            if segment == 0 && !unreadMessages.isEmpty {
                Button("Mark all read") { Task { await app.markAllRead() } }
            }
        }
        .navigationDestination(for: InboxItem.self) { InboxDetailView(item: $0) }
        .navigationDestination(for: ListRoute.self) { ListDetailView(listID: $0.id) }
        .refreshable { await app.refresh() }
    }

    private var segments: [BadgedSegments.Segment] {
        var result = [BadgedSegments.Segment(tag: 0, title: "Messages", count: unreadMessages.count, color: DAXTheme.accent)]
        if app.can("app.lists") {
            result.append(.init(tag: 1, title: "Lists", count: listSuggestions, color: DAXTheme.accent))
        }
        if app.can("app.systems") {
            result.append(.init(tag: 2, title: "Alerts", count: app.activeAlerts.count, color: .red))
        }
        return result
    }

    // MARK: Messages

    private var messages: some View {
        List {
            if app.inbox.isEmpty {
                ContentUnavailableView("All caught up", systemImage: "tray",
                                       description: Text("Briefings, messages and anything DAX sends you appear here."))
                    .listRowBackground(Color.clear)
            }
            if !unreadMessages.isEmpty {
                Section("Unread · \(unreadMessages.count)") {
                    ForEach(unreadMessages) { messageRow($0) }
                }
            }
            if !readMessages.isEmpty {
                Section(unreadMessages.isEmpty ? "All read" : "Read") {
                    ForEach(readMessages) { messageRow($0) }
                }
            }
        }
        .scrollContentBackground(.hidden)
    }

    private func messageRow(_ item: InboxItem) -> some View {
        NavigationLink(value: item) { InboxRow(item: item, revealed: app.revealedSensitive.contains(item.id)) }
            .listRowBackground(item.read ? DAXTheme.card : DAXTheme.accent.opacity(0.14))
            .swipeActions(edge: .trailing) {
                Button("Delete", role: .destructive) { Task { await app.deleteInbox(item) } }
            }
            .swipeActions(edge: .leading) {
                Button(item.read ? "Unread" : "Read", systemImage: item.read ? "envelope.badge" : "envelope.open") {
                    Task { await app.setRead(item, !item.read) }
                }
                .tint(DAXTheme.accent)
            }
            .contextMenu {
                Button(item.read ? "Mark as unread" : "Mark as read", systemImage: item.read ? "envelope.badge" : "envelope.open") {
                    Task { await app.setRead(item, !item.read) }
                }
                Button("Delete", systemImage: "trash", role: .destructive) { Task { await app.deleteInbox(item) } }
            }
    }

    // MARK: Alerts

    private var alertsList: some View {
        List {
            Picker("Alerts", selection: $showAcknowledged) {
                Text("Active · \(app.activeAlerts.count)").tag(false)
                Text("Acknowledged · \(acknowledgedAlerts.count)").tag(true)
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)

            let shown = showAcknowledged ? acknowledgedAlerts : app.activeAlerts.sorted { $0.createdAt > $1.createdAt }
            if shown.isEmpty {
                ContentUnavailableView(showAcknowledged ? "Nothing acknowledged" : "All clear",
                                       systemImage: showAcknowledged ? "tray" : "checkmark.shield",
                                       description: Text(showAcknowledged
                                                         ? "Alerts you acknowledge move here, so you can review or reopen them."
                                                         : "No open alerts from Uptime Kuma or the gateway."))
                    .listRowBackground(Color.clear)
            }
            ForEach(shown) { alert in
                AlertRow(alert: alert)
                    .overlay(alignment: .bottomTrailing) {
                        if alert.sentryEvent != nil && !alert.acknowledged {
                            Text("Approve or deny").font(.caption2.bold()).foregroundStyle(.red)
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(Color.red.opacity(0.15), in: Capsule()).padding(8)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { if let event = alert.sentryEvent, !alert.acknowledged { deciding = event } }
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    .listRowBackground(Color.clear)
                    .swipeActions {
                        if alert.acknowledged {
                            Button("Reopen", systemImage: "arrow.uturn.backward") { Task { await app.setAcknowledged(alert, false) } }
                                .tint(.orange)
                        } else {
                            Button("Acknowledge", systemImage: "checkmark") { Task { await app.setAcknowledged(alert, true) } }
                                .tint(.green)
                        }
                    }
                    .contextMenu {
                        if alert.acknowledged {
                            Button("Mark as unacknowledged", systemImage: "arrow.uturn.backward") { Task { await app.setAcknowledged(alert, false) } }
                        } else {
                            Button("Acknowledge", systemImage: "checkmark") { Task { await app.setAcknowledged(alert, true) } }
                        }
                    }
            }
        }
        .scrollContentBackground(.hidden)
        .sheet(item: $deciding) { event in
            NavigationStack { SentryDecisionView(event: event) }.presentationDetents([.medium, .large])
        }
    }
}

/// Segmented control that shows a count on each segment, so you can see where the new things are.
struct BadgedSegments: View {
    struct Segment: Identifiable {
        let tag: Int
        let title: String
        let count: Int
        let color: Color
        var id: Int { tag }
    }

    @Binding var selection: Int
    let segments: [Segment]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(segments) { segment in
                let selected = segment.tag == selection
                Button {
                    withAnimation(.snappy(duration: 0.2)) { selection = segment.tag }
                } label: {
                    HStack(spacing: 6) {
                        Text(segment.title).font(.subheadline.weight(selected ? .semibold : .regular))
                        if segment.count > 0 {
                            Text("\(segment.count)")
                                .font(.caption2.bold())
                                .monospacedDigit()
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(segment.color, in: Capsule())
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(selected ? Color.white.opacity(0.16) : Color.clear, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(segment.count > 0 ? "\(segment.title), \(segment.count) new" : segment.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4)
        .background(DAXTheme.card, in: Capsule())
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
                    Circle().fill(DAXTheme.accent).frame(width: 10, height: 10)
                        .overlay(Circle().stroke(DAXTheme.background, lineWidth: 2))
                        .offset(x: 5, y: -3)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(item.title).font(.subheadline.weight(item.read ? .regular : .bold)).lineLimit(1)
                        .foregroundStyle(item.read ? .secondary : .primary)
                    Spacer()
                    Text(item.createdAt.formatted(.relative(presentation: .named)))
                        .font(.caption2.weight(item.read ? .regular : .semibold))
                        .foregroundStyle(item.read ? Color.secondary : DAXTheme.accent)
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
