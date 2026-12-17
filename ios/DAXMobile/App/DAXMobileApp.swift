import SwiftUI

@main
struct DAXMobileApp: App {
    @StateObject private var appState = DAXAppState()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(appState)
                .preferredColorScheme(.dark)
                .tint(DAXTheme.accent)
                .onOpenURL { appState.handle($0) }
        }
        .onChange(of: scenePhase) { _, phase in
            // Re-lock whenever the app leaves the foreground.
            if phase == .background { appState.lock() }
        }
    }
}

enum DAXTheme {
    static let accent = Color(red: 0.25, green: 0.72, blue: 1.0)
    static let background = Color(red: 0.02, green: 0.04, blue: 0.08)
    static let card = Color.white.opacity(0.06)

    static func color(forStatus status: String) -> Color {
        switch status.lowercased() {
        case "up", "online", "running": return .green
        case "down", "offline", "stopped", "critical": return .red
        case "pending", "warning", "paused": return .orange
        case "maintenance", "info": return .blue
        default: return .gray
        }
    }
}

struct RootView: View {
    @EnvironmentObject var app: DAXAppState

    var body: some View {
        Group {
            if DemoMode.screen == "permissions" {
                NavigationStack { DeviceDataAccessView(permissions: app.permissions) }
            } else if DemoMode.screen == "settings" {
                NavigationStack { SettingsView() }
            } else if DemoMode.screen == "people" {
                NavigationStack { PeopleView() }
            } else if DemoMode.screen == "leaving", let user = app.people.first(where: { $0.deletion != nil }) {
                NavigationStack { PersonEditorView(user: user) }
            } else if DemoMode.screen == "devices" {
                NavigationStack { DevicesView() }
            } else if DemoMode.screen == "connect" {
                NavigationStack { ConnectionMethodView() }
            } else if DemoMode.screen == "person" {
                NavigationStack { PersonEditorView(user: app.people.first { $0.role == .guest } ?? app.people[0]) }
            } else if DemoMode.screen == "list", let list = app.lists.first {
                NavigationStack { ListDetailView(listID: list.id) }
            } else if DemoMode.screen == "invite", let user = app.people.first(where: { $0.id == "alex" }) {
                NavigationStack { InviteView(user: user) }
            } else if DemoMode.screen == "routines" {
                NavigationStack { RoutinesView() }
            } else if DemoMode.screen == "activity" {
                NavigationStack { ActivityView() }
            } else if DemoMode.screen == "history" {
                NavigationStack { ConversationHistoryView() }
            } else if DemoMode.screen == "voice" {
                VoiceModeView()
            } else if DemoMode.screen == "briefing", let item = app.inbox.first {
                NavigationStack { InboxDetailView(item: item) }
            } else if !app.isUnlocked {
                LockView()
            } else if !app.isPaired {
                NavigationStack { PairingView() }
            } else {
                MainTabView()
            }
        }
        .animation(.easeInOut(duration: 0.25), value: app.isUnlocked)
        .animation(.easeInOut(duration: 0.25), value: app.isPaired)
    }
}

struct MainTabView: View {
    @EnvironmentObject var app: DAXAppState

    var body: some View {
        TabView(selection: $app.selectedTab) {
            NavigationStack { HomeView() }
                .tabItem { Label("Overview", systemImage: "square.grid.2x2.fill") }
                .tag(0)
            if app.canUseHouse || app.can("app.cameras") {
                NavigationStack { HouseTabView() }
                    .tabItem { Label("House", systemImage: "house.fill") }
                    .tag(1)
            }
            if app.can("app.askdax") {
                NavigationStack { AskDAXView() }
                    .tabItem { Label("Ask DAX", systemImage: "bubble.left.and.text.bubble.right.fill") }
                    .tag(2)
            }
            NavigationStack { InboxView() }
                .tabItem { Label("Inbox", systemImage: "tray.fill") }
                .badge(app.unreadCount)
                .tag(3)
            if app.can("app.systems") {
                NavigationStack { SystemsView() }
                    .tabItem { Label("Systems", systemImage: "server.rack") }
                    .tag(4)
            }
        }
        .task {
            // Poll while the tab view is on screen.
            while !Task.isCancelled {
                await app.refresh()
                try? await Task.sleep(nanoseconds: 30_000_000_000)
            }
        }
    }
}
