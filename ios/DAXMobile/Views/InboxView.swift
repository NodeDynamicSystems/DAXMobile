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

struct InboxView: View {
    @EnvironmentObject var app: DAXAppState
    @State private var filter = 0     // 0 all, 1 from DAX, 2 alerts

    private enum Row: Identifiable {
        case item(InboxItem)
        case alert(DAXAlert)
        var id: String {
            switch self { case .item(let i): return "i-\(i.id)"; case .alert(let a): return "a-\(a.id)" }
        }
        var date: Date {
            switch self { case .item(let i): return i.createdAt; case .alert(let a): return a.createdAt }
        }
    }

    private var rows: [Row] {
        var result: [Row] = []
        if filter != 2 { result += app.inbox.map(Row.item) }
        if filter != 1 { result += app.alerts.filter { !$0.acknowledged || filter == 2 }.map(Row.alert) }
        return result.sorted { $0.date > $1.date }
    }

    var body: some View {
        List {
            Picker("Show", selection: $filter) {
                Text("All").tag(0)
                Text("From DAX").tag(1)
                Text("Alerts").tag(2)
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)

            if rows.isEmpty {
                ContentUnavailableView("All caught up", systemImage: "tray",
                                       description: Text("Briefings, messages and anything DAX sends you will appear here."))
                    .listRowBackground(Color.clear)
            }

            ForEach(rows) { row in
                switch row {
                case .item(let item):
                    NavigationLink(value: item) { InboxRow(item: item, revealed: app.revealedSensitive.contains(item.id)) }
                        .swipeActions(edge: .trailing) {
                            Button("Delete", role: .destructive) { Task { await app.deleteInbox(item) } }
                        }
                        .swipeActions(edge: .leading) {
                            Button(item.read ? "Unread" : "Read") { Task { await app.setRead(item, !item.read) } }
                                .tint(DAXTheme.accent)
                        }
                case .alert(let alert):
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
        }
        .scrollContentBackground(.hidden)
        .background(DAXTheme.background.ignoresSafeArea())
        .navigationTitle("Inbox")
        .navigationDestination(for: InboxItem.self) { InboxDetailView(item: $0) }
        .refreshable { await app.refresh() }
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
