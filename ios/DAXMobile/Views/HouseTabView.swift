import SwiftUI

/// The House tab: Home Assistant devices, Frigate cameras and the shopping list.
struct HouseTabView: View {
    @EnvironmentObject var app: DAXAppState
    @State private var segment = DemoMode.screen == "cameras" ? 1 : DemoMode.screen == "lists" ? 2 : 0

    var body: some View {
        VStack(spacing: 0) {
            Picker("Show", selection: $segment) {
                Text("Devices").tag(0)
                Text("Cameras").tag(1)
                Text("Lists").tag(2)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.bottom, 6)

            switch segment {
            case 0: HouseView()
            case 1: CamerasView()
            default: ShoppingListView(grocery: app.grocery)
            }
        }
        .background(DAXTheme.background.ignoresSafeArea())
        .navigationTitle("House")
    }
}
