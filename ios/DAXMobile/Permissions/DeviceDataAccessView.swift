//
// DeviceDataAccessView.swift
// DAXMobile
//
// Based on the recovered revision; updated for async requests.
//

import SwiftUI

struct DeviceDataAccessView: View {
    @ObservedObject var permissions: PermissionsManager
    @State private var requestingAll = false

    var body: some View {
        List {
            Section {
                Button {
                    requestingAll = true
                    Task {
                        await permissions.requestAll()
                        requestingAll = false
                    }
                } label: {
                    HStack {
                        Spacer()
                        if requestingAll { ProgressView().tint(.white) }
                        Label("Request All Recommended Access", systemImage: "checkmark.shield.fill")
                            .font(.headline)
                        Spacer()
                    }
                    .foregroundStyle(.white)
                    .padding(.vertical, 10)
                }
                .listRowBackground(Color.accentColor)
                .disabled(requestingAll)
            } footer: {
                Text("iOS shows each prompt once. If something was denied, tapping its row opens Settings.")
            }

            Section("Location") {
                Button { permissions.requestLocation() } label: {
                    row(title: "Location", detail: locationDetail, status: permissions.locationStatus)
                }
            }

            Section("Personal data") {
                asyncRow("Calendar", permissions.calendarStatus) { await permissions.requestCalendar() }
                asyncRow("Reminders", permissions.reminderStatus) { await permissions.requestReminders() }
                asyncRow("Contacts", permissions.contactsStatus) { await permissions.requestContacts() }
                asyncRow("Photos", permissions.photoStatus) { await permissions.requestPhotos() }
                if let note = permissions.eventKitNote {
                    Text(note).font(.caption).foregroundStyle(.orange)
                }
            }

            Section("Alerts") {
                asyncRow("Notifications", permissions.notificationStatus) { await permissions.requestNotifications() }
            }

            Section("Voice & sensors") {
                asyncRow("Microphone", permissions.microphoneStatus) { await permissions.requestMicrophone() }
                asyncRow("Speech recognition", permissions.speechStatus) { await permissions.requestSpeech() }
                asyncRow("Camera", permissions.cameraStatus) { await permissions.requestCamera() }
                asyncRow("Motion & fitness", permissions.motionStatus) { await permissions.requestMotion() }
            }

            Section {
                Button("Open iOS Settings") { permissions.openSettings() }
            } footer: {
                Text("Granting access doesn't send anything by itself. Ask DAX only includes location and calendar when they're switched on in Settings › Context.")
            }
        }
        .navigationTitle("Permissions & Privacy")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { permissions.refreshAllStatuses() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            permissions.refreshAllStatuses()
        }
    }

    private var locationDetail: String {
        switch permissions.locationAuthLevel {
        case .notDetermined: return "Not requested yet"
        case .whenInUse: return "While using the app. Tap to request Always."
        case .always: return "Always (background and in-app)"
        case .denied: return "Denied. Tap to open Settings."
        case .restricted: return "Restricted by the system"
        }
    }

    private func asyncRow(_ title: String, _ status: PermissionsManager.PermissionStatus,
                          action: @escaping () async -> Void) -> some View {
        Button { Task { await action() } } label: {
            row(title: title, detail: statusText(status), status: status)
        }
    }

    private func row(title: String, detail: String, status: PermissionsManager.PermissionStatus) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon(status))
                .foregroundStyle(color(status))
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(.primary)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 2)
    }

    private func statusText(_ s: PermissionsManager.PermissionStatus) -> String {
        switch s {
        case .notDetermined: return "Not requested yet"
        case .authorized: return "Allowed"
        case .denied: return "Denied. Tap to open Settings."
        case .restricted: return "Restricted by the system"
        case .limited: return "Limited access"
        case .unavailable: return "Not available on this device"
        }
    }

    private func icon(_ s: PermissionsManager.PermissionStatus) -> String {
        switch s {
        case .authorized: return "checkmark.circle.fill"
        case .denied: return "xmark.octagon.fill"
        case .restricted, .limited: return "exclamationmark.triangle.fill"
        case .notDetermined: return "questionmark.circle"
        case .unavailable: return "slash.circle"
        }
    }

    private func color(_ s: PermissionsManager.PermissionStatus) -> Color {
        switch s {
        case .authorized: return .green
        case .denied: return .red
        case .restricted, .limited: return .orange
        case .notDetermined, .unavailable: return .gray
        }
    }
}
