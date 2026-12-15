import SwiftUI

struct AskDAXView: View {
    @EnvironmentObject var app: DAXAppState
    @State private var draft = ""
    @FocusState private var inputFocused: Bool

    private let suggestions = [
        "Is everything healthy?",
        "Which VMs are using the most memory?",
        "What's on my calendar today?",
        "Give me a morning briefing",
        "Turn off all the lights",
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
            if !app.chat.isEmpty {
                Button("Clear", systemImage: "trash") { app.clearChat() }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            DAXRing(size: 80).padding(.top, 40)
            Text("Ask about your servers, schedule or anything else.")
                .font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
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
            Button {
                submit(draft)
            } label: {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 32))
            }
            .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || app.isSending)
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

struct MessageBubble: View {
    let message: ChatMessage
    private var isUser: Bool { message.role == "user" }

    var body: some View {
        HStack {
            if isUser { Spacer(minLength: 40) }
            VStack(alignment: isUser ? .trailing : .leading, spacing: 4) {
                Text(LocalizedStringKey(message.content))   // renders basic Markdown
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
