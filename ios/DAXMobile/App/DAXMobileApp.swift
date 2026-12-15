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
    @State private var selection = DemoMode.isOn ? DemoMode.tab : 0

    var body: some View {
        TabView(selection: $selection) {
            NavigationStack { HomeView() }
                .tabItem { Label("Overview", systemImage: "square.grid.2x2.fill") }
                .tag(0)
            NavigationStack { HouseView() }
                .tabItem { Label("House", systemImage: "house.fill") }
                .tag(1)
            NavigationStack { NodesView() }
                .tabItem { Label("Nodes", systemImage: "server.rack") }
                .tag(2)
            NavigationStack { AskDAXView() }
                .tabItem { Label("Ask DAX", systemImage: "bubble.left.and.text.bubble.right.fill") }
                .tag(3)
            NavigationStack { AlertsView() }
                .tabItem { Label("Alerts", systemImage: "bell.badge.fill") }
                .badge(app.activeAlerts.count)
                .tag(4)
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
