import SwiftUI

/// The House tab: Home Assistant devices and Frigate cameras.
struct HouseTabView: View {
    @EnvironmentObject var app: DAXAppState
    @State private var segment = DemoMode.screen == "cameras" ? 1 : 0

    var body: some View {
        VStack(spacing: 0) {
            Picker("Show", selection: $segment) {
                Text("Devices").tag(0)
                Text("Cameras").tag(1)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.bottom, 6)

            switch segment {
            case 0: HouseView()
            default: CamerasView()
            }
        }
        .background(DAXTheme.background.ignoresSafeArea())
        .navigationTitle("House")
    }
}
