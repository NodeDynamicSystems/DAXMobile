import SwiftUI

/// The House tab: Home Assistant devices and Frigate cameras.
struct HouseTabView: View {
    @EnvironmentObject var app: DAXAppState
    @State private var segment = DemoMode.screen == "cameras" ? 1 : 0

    var body: some View {
        VStack(spacing: 0) {
            OfflineBanner().padding(.horizontal).padding(.bottom, app.offlineSince == nil ? 0 : 8)
            if app.canUseHouse && app.can("app.cameras") {
                Picker("Show", selection: $segment) {
                    Text("Devices").tag(0)
                    Text("Cameras").tag(1)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.bottom, 6)
            }

            if app.canUseHouse && (segment == 0 || !app.can("app.cameras")) {
                HouseView()
            } else {
                CamerasView()
            }
        }
        .background(DAXTheme.background.ignoresSafeArea())
        .navigationTitle("House")
    }
}
