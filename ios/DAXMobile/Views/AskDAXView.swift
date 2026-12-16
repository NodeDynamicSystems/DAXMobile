import SwiftUI

struct AskDAXView: View {
    @EnvironmentObject var app: DAXAppState
    @State private var draft = ""
    @State private var showHistory = false
    @State private var showVoice = false
    @FocusState private var inputFocused: Bool

    private let suggestions = [
        "Give me a morning briefing",
        "Is everything healthy?",
        "Turn off all the lights",
        "Is the front door locked?",
        "What's on my calendar today?",
    ]

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if app.chat.isEmpty { emptyState }
                        ForEach(app.chat) { message in
                            MessageBubble(message: message).id(message.id)
                        }
                        if app.isSending {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("DAX is thinking…").font(.caption).foregroundStyle(.secondary)
                            }
                            .id("thinking")
                        }
                        if let error = app.chatError {
                            Label(error, systemImage: "exclamationmark.triangle")
                                .font(.footnote).foregroundStyle(.red)
                        }
                    }
                    .padding()
                }
                .scrollDismissesKeyboard(.interactively)
                .defaultScrollAnchor(.bottom)
                .onAppear { proxy.scrollTo(app.chat.last?.id, anchor: .bottom) }
                .onChange(of: app.chat.count) { _, _ in
                    withAnimation { proxy.scrollTo(app.chat.last?.id, anchor: .bottom) }
                }
                .onChange(of: app.isSending) { _, sending in
                    if sending { withAnimation { proxy.scrollTo("thinking", anchor: .bottom) } }
                }
            }

            inputBar
        }
        .background(DAXTheme.background.ignoresSafeArea())
        .navigationTitle("Ask DAX")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { showHistory = true } label: { Image(systemName: "clock.arrow.circlepath") }
                    .accessibilityLabel("History")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { app.startNewConversation() } label: { Image(systemName: "square.and.pencil") }
                    .accessibilityLabel("New conversation")
                    .disabled(app.chat.isEmpty)
            }
        }
        .onAppear { app.beginAskDAXSession() }
        .sheet(isPresented: $showHistory) {
            NavigationStack { ConversationHistoryView() }
        }
        .fullScreenCover(isPresented: $showVoice) {
            VoiceModeView()
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            DAXRing(size: 80).padding(.top, 40)
            Text("Ask about your servers, home, schedule or anything else.")
                .font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button {
                showVoice = true
            } label: {
                Label("Talk to DAX", systemImage: "waveform")
                    .font(.headline)
                    .padding(.horizontal, 8)
            }
            .buttonStyle(.borderedProminent)
            ForEach(suggestions, id: \.self) { suggestion in
                Button(suggestion) { submit(suggestion) }
                    .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Message DAX", text: $draft, axis: .vertical)
                .lineLimit(1...5)
                .focused($inputFocused)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(DAXTheme.card, in: RoundedRectangle(cornerRadius: 20))
            if draft.trimmingCharacters(in: .whitespaces).isEmpty {
                Button {
                    inputFocused = false
                    showVoice = true
                } label: {
                    Image(systemName: "waveform.circle.fill").font(.system(size: 32))
                }
                .accessibilityLabel("Voice conversation")
            } else {
                Button {
                    submit(draft)
                } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 32))
                }
                .disabled(app.isSending)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
    }

    private func submit(_ text: String) {
        draft = ""
        Task { await app.send(text) }
    }
}

// MARK: - History

struct ConversationHistoryView: View {
    @EnvironmentObject var app: DAXAppState
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var confirmDeleteAll = false

    private var filtered: [Conversation] {
        guard !search.isEmpty else { return app.conversations }
        return app.conversations.filter { conversation in
            conversation.messages.contains { $0.content.localizedCaseInsensitiveContains(search) }
        }
    }

    var body: some View {
        List {
            if app.conversations.isEmpty {
                ContentUnavailableView("No conversations yet", systemImage: "bubble.left.and.bubble.right",
                                       description: Text("Your chats and voice conversations with DAX are saved here, on this iPhone."))
            }
            ForEach(groups, id: \.title) { group in
                Section(group.title) {
                    ForEach(group.items) { conversation in
                        Button {
                            app.open(conversation)
                            dismiss()
                        } label: {
                            HistoryRow(conversation: conversation)
                        }
                        .buttonStyle(.plain)
                        .swipeActions {
                            Button("Delete", role: .destructive) { app.delete(conversation) }
                        }
                    }
                }
            }
        }
        .searchable(text: $search, prompt: "Search conversations")
        .navigationTitle("History")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Delete all conversations", role: .destructive) { confirmDeleteAll = true }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .confirmationDialog("Delete every saved conversation?", isPresented: $confirmDeleteAll, titleVisibility: .visible) {
            Button("Delete all", role: .destructive) { app.deleteAllConversations() }
        }
    }

    private struct HistoryGroup { let title: String; let items: [Conversation] }

    private var groups: [HistoryGroup] {
        let calendar = Calendar.current
        var today: [Conversation] = [], yesterday: [Conversation] = [], week: [Conversation] = [], older: [Conversation] = []
        for c in filtered {
            if calendar.isDateInToday(c.updatedAt) { today.append(c) }
            else if calendar.isDateInYesterday(c.updatedAt) { yesterday.append(c) }
            else if c.updatedAt > Date().addingTimeInterval(-7 * 86_400) { week.append(c) }
            else { older.append(c) }
        }
        return [HistoryGroup(title: "Today", items: today), HistoryGroup(title: "Yesterday", items: yesterday),
                HistoryGroup(title: "Previous 7 days", items: week), HistoryGroup(title: "Older", items: older)]
            .filter { !$0.items.isEmpty }
    }
}

struct HistoryRow: View {
    let conversation: Conversation

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: conversation.usedVoice ? "waveform" : "text.bubble")
                .foregroundStyle(DAXTheme.accent)
                .frame(width: 22)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(conversation.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(conversation.preview).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Text(conversation.updatedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 2)
    }
}

// MARK: - Voice

struct VoiceModeView: View {
    @EnvironmentObject var app: DAXAppState
    @Environment(\.dismiss) private var dismiss
    @StateObject private var voice = VoiceController()

    private var recent: [ChatMessage] { Array(app.chat.suffix(6)) }

    var body: some View {
        ZStack {
            DAXTheme.background.ignoresSafeArea()
            VStack(spacing: 24) {
                HStack {
                    Label("Transcript saved to History", systemImage: "text.bubble")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        voice.stop()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill").font(.title).foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("End voice conversation")
                }
                .padding(.horizontal)

                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(recent) { message in
                                Group {
                                    if message.role == "user" {
                                        Text(message.content)
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(DAXTheme.accent)
                                            .multilineTextAlignment(.trailing)
                                            .frame(maxWidth: .infinity, alignment: .trailing)
                                    } else {
                                        MarkdownText(message.content)
                                    }
                                }
                                .id(message.id)
                            }
                            if !voice.transcript.isEmpty && voice.phase == .listening {
                                Text(voice.transcript)
                                    .foregroundStyle(DAXTheme.accent.opacity(0.6))
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                    .multilineTextAlignment(.trailing)
                                    .id("live")
                            }
                        }
                        .padding(.horizontal, 24)
                    }
                    .defaultScrollAnchor(.bottom)
                    .onChange(of: app.chat.count) { _, _ in
                        withAnimation { proxy.scrollTo(app.chat.last?.id, anchor: .bottom) }
                    }
                    .onChange(of: voice.transcript) { _, _ in proxy.scrollTo("live", anchor: .bottom) }
                }
                .frame(maxHeight: .infinity)

                Button { voice.tapRing() } label: {
                    ZStack {
                        Circle()
                            .fill(DAXTheme.accent.opacity(0.12))
                            .frame(width: 230, height: 230)
                            .scaleEffect(1 + voice.level * 0.35)
                            .animation(.easeOut(duration: 0.12), value: voice.level)
                        DAXRing(size: 170, pulse: voice.phase == .thinking || voice.phase == .speaking)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(statusText)

                Text(statusText).font(.headline)
                if let error = voice.errorMessage {
                    Text(error).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center).padding(.horizontal)
                }

                HStack(spacing: 40) {
                    Button {
                        voice.muted.toggle()
                        if voice.muted { voice.stop() } else { Task { await voice.start() } }
                    } label: {
                        Image(systemName: voice.muted ? "mic.slash.fill" : "mic.fill")
                            .font(.title2)
                            .frame(width: 64, height: 64)
                            .background(voice.muted ? Color.red.opacity(0.3) : DAXTheme.card, in: Circle())
                    }
                    .accessibilityLabel(voice.muted ? "Unmute" : "Mute")
                    Button {
                        voice.stop()
                        dismiss()
                    } label: {
                        Image(systemName: "phone.down.fill")
                            .font(.title2)
                            .foregroundStyle(.white)
                            .frame(width: 64, height: 64)
                            .background(Color.red, in: Circle())
                    }
                    .accessibilityLabel("End")
                }
                .padding(.bottom, 24)
            }
            .padding(.top)
        }
        .preferredColorScheme(.dark)
        .task {
            voice.respond = { [weak app] text in
                await app?.send(text, viaVoice: true)
            }
            if !DemoMode.isScreenshotRun { await voice.start() }
        }
        .onDisappear { voice.stop() }
    }

    private var statusText: String {
        if voice.muted { return "Muted" }
        switch voice.phase {
        case .idle: return "Starting…"
        case .listening: return voice.transcript.isEmpty ? "Listening…" : "Listening… tap to send"
        case .thinking: return "Thinking…"
        case .speaking: return "Speaking… tap to interrupt"
        }
    }
}

struct MessageBubble: View {
    let message: ChatMessage
    private var isUser: Bool { message.role == "user" }

    var body: some View {
        HStack {
            if isUser { Spacer(minLength: 40) }
            VStack(alignment: isUser ? .trailing : .leading, spacing: 4) {
                Group {
                    if isUser {
                        Text(message.content)
                    } else {
                        MarkdownText(message.content)   // paragraphs, lists and bold
                    }
                }
                    .textSelection(.enabled)
                    .padding(12)
                    .background(isUser ? DAXTheme.accent.opacity(0.85) : DAXTheme.card,
                                in: RoundedRectangle(cornerRadius: 16))
                    .foregroundStyle(isUser ? Color.black : Color.primary)
                ForEach(message.pendingActions) { pending in
                    PendingActionCard(pending: pending)
                }
                if !message.toolsUsed.isEmpty {
                    Text("Checked: " + message.toolsUsed.joined(separator: ", "))
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            if !isUser { Spacer(minLength: 40) }
        }
    }
}


/// A device change proposed by Ask DAX, with Confirm and Cancel.
struct PendingActionCard: View {
    @EnvironmentObject var app: DAXAppState
    let pending: PendingAction

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: icon).foregroundStyle(color).font(.title3)
                Text(pending.description).font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 8) {
                Spacer()
                controls
            }
        }
        .padding(12)
        .background(DAXTheme.card, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(color.opacity(0.5), lineWidth: 1))
    }

    @ViewBuilder
    private var controls: some View {
        switch app.actionStatus[pending.id] {
        case nil:
            Button("Cancel") { Task { await app.cancel(pending) } }
                .buttonStyle(.bordered)
                .controlSize(.small)
            Button {
                Task { await app.confirm(pending) }
            } label: {
                Label("Confirm", systemImage: pending.requiresBiometrics ? "faceid" : "checkmark")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        case .working?:
            ProgressView()
        case .done?:
            Text("Done").font(.caption.bold()).foregroundStyle(.green)
        case .cancelled?:
            Text("Cancelled").font(.caption).foregroundStyle(.secondary)
        case .failed(let message)?:
            Text(message).font(.caption).foregroundStyle(.red).lineLimit(2)
        }
    }

    private var icon: String {
        switch app.actionStatus[pending.id] {
        case .done?: return "checkmark.circle.fill"
        case .cancelled?: return "xmark.circle"
        case .failed?: return "exclamationmark.triangle.fill"
        default: return "hand.tap.fill"
        }
    }

    private var color: Color {
        switch app.actionStatus[pending.id] {
        case .done?: return .green
        case .cancelled?: return .gray
        case .failed?: return .red
        default: return DAXTheme.accent
        }
    }
}
