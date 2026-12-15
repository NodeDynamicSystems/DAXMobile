import SwiftUI

struct LockView: View {
    @EnvironmentObject var app: DAXAppState
    @State private var failed = false
    @State private var pulse = false

    var body: some View {
        ZStack {
            DAXTheme.background.ignoresSafeArea()
            VStack(spacing: 28) {
                Spacer()
                DAXRing(size: 170, pulse: pulse)
                VStack(spacing: 6) {
                    Text("DAX").font(.system(size: 34, weight: .semibold, design: .rounded))
                    Text("Precision. Privacy. Performance.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                if failed {
                    Text("Authentication failed").font(.footnote).foregroundStyle(.red)
                }
                Button {
                    Task { await attempt() }
                } label: {
                    Label("Unlock with \(BiometricAuth.biometryName)", systemImage: "faceid")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
                .buttonStyle(.borderedProminent)
                .padding(.horizontal, 32)
                .padding(.bottom, 40)
            }
        }
        .task {
            withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) { pulse = true }
            if !DemoMode.isOn { await attempt() }
        }
    }

    private func attempt() async {
        failed = !(await app.unlock())
    }
}

/// The glowing DAX ring from the app icon, drawn in SwiftUI.
struct DAXRing: View {
    var size: CGFloat
    var pulse: Bool = false

    var body: some View {
        ZStack {
            Circle()
                .stroke(DAXTheme.accent.opacity(0.25), lineWidth: size * 0.09)
                .blur(radius: size * 0.08)
            Circle()
                .stroke(DAXTheme.accent, lineWidth: size * 0.035)
            Circle()
                .trim(from: 0.05, to: 0.30)
                .stroke(DAXTheme.accent.opacity(0.7), style: StrokeStyle(lineWidth: size * 0.012, lineCap: .round))
                .padding(-size * 0.07)
            Circle()
                .trim(from: 0.55, to: 0.80)
                .stroke(DAXTheme.accent.opacity(0.7), style: StrokeStyle(lineWidth: size * 0.012, lineCap: .round))
                .padding(-size * 0.07)
            Text("DAX")
                .font(.system(size: size * 0.24, weight: .bold, design: .rounded))
                .foregroundStyle(DAXTheme.accent)
                .shadow(color: DAXTheme.accent.opacity(0.8), radius: size * 0.05)
        }
        .frame(width: size, height: size)
        .scaleEffect(pulse ? 1.03 : 0.97)
        .opacity(pulse ? 1 : 0.85)
    }
}
