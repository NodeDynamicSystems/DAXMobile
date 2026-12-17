import SwiftUI

/// Shown at the top of a tab when the gateway can't be reached and the tab shows the last known state.
struct OfflineBanner: View {
    @EnvironmentObject private var app: DAXAppState

    var body: some View {
        if let since = app.offlineSince {
            HStack(spacing: 10) {
                Image(systemName: "icloud.slash.fill").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Not live").font(.subheadline.weight(.semibold))
                    Text("Can't reach DAX. Showing what it reported \(since.formatted(.relative(presentation: .named))). Controls won't work until it's back.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button {
                    Task { await app.refresh() }
                } label: {
                    if app.isRefreshing { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                }
                .accessibilityLabel("Try again")
            }
            .padding(12)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.orange.opacity(0.35)))
        }
    }
}
