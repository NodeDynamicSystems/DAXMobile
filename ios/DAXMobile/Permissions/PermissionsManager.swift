//
// PermissionsManager.swift
// DAXMobile
//
// Rebuilt from the recovered revisions (C, D and E) with current iOS 17 APIs.
// Only permissions that need nothing beyond an Info.plist key are included, so
// nothing here can trigger the old abort_with_payload crashes. HealthKit,
// HomeKit and Focus need entitlements and will be added as separate steps.
//

import Foundation
import UIKit
import Combine
import CoreLocation
import UserNotifications
import Photos
import EventKit
import Contacts
import AVFoundation
import Speech
import CoreMotion

@MainActor
final class PermissionsManager: NSObject, ObservableObject {

    enum PermissionStatus: String {
        case notDetermined, authorized, denied, restricted, limited, unavailable
    }

    enum LocationAuthLevel: String {
        case notDetermined, whenInUse, always, denied, restricted
    }

    @Published var locationStatus: PermissionStatus = .notDetermined
    @Published var locationAuthLevel: LocationAuthLevel = .notDetermined
    @Published var notificationStatus: PermissionStatus = .notDetermined
    @Published var photoStatus: PermissionStatus = .notDetermined
    @Published var calendarStatus: PermissionStatus = .notDetermined
    @Published var reminderStatus: PermissionStatus = .notDetermined
    @Published var contactsStatus: PermissionStatus = .notDetermined
    @Published var cameraStatus: PermissionStatus = .notDetermined
    @Published var microphoneStatus: PermissionStatus = .notDetermined
    @Published var speechStatus: PermissionStatus = .notDetermined
    @Published var motionStatus: PermissionStatus = .notDetermined

    private let locationManager = CLLocationManager()
    private let eventStore = EKEventStore()
    private let contactStore = CNContactStore()
    private let motionManager = CMMotionActivityManager()

    override init() {
        super.init()
        locationManager.delegate = self
        refreshAllStatuses()
    }

    // MARK: - Public API

    /// "Request All Recommended Access". Requests run one after another so
    /// iOS never tries to show two system prompts at once.
    func requestAll() async {
        await requestLocationAsync()
        await requestNotifications()
        await requestCalendar()
        await requestReminders()
        await requestContacts()
        await requestPhotos()
        await requestCamera()
        await requestMicrophone()
        await requestSpeech()
        await requestMotion()
        refreshAllStatuses()
    }

    func refreshAllStatuses() {
        updateLocationStatus()
        photoStatus = map(PHPhotoLibrary.authorizationStatus(for: .readWrite))
        calendarStatus = map(EKEventStore.authorizationStatus(for: .event))
        reminderStatus = map(EKEventStore.authorizationStatus(for: .reminder))
        contactsStatus = map(CNContactStore.authorizationStatus(for: .contacts))
        cameraStatus = map(AVCaptureDevice.authorizationStatus(for: .video))
        microphoneStatus = map(AVAudioApplication.shared.recordPermission)
        speechStatus = map(SFSpeechRecognizer.authorizationStatus())
        motionStatus = CMMotionActivityManager.isActivityAvailable()
            ? map(CMMotionActivityManager.authorizationStatus())
            : .unavailable
        Task { await updateNotificationStatus() }
    }

    func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    // MARK: - Location (two steps: When In Use, then Always)

    private var locationWaiter: CheckedContinuation<Void, Never>?
    private var locationWaiterToken: UUID?

    func requestLocation() {
        Task { await requestLocationAsync() }
    }

    private func requestLocationAsync() async {
        switch locationManager.authorizationStatus {
        case .notDetermined:
            await waitForLocationChange { self.locationManager.requestWhenInUseAuthorization() }
            if locationManager.authorizationStatus == .authorizedWhenInUse {
                await waitForLocationChange(timeout: 3) { self.locationManager.requestAlwaysAuthorization() }
            }
        case .authorizedWhenInUse:
            await waitForLocationChange(timeout: 3) { self.locationManager.requestAlwaysAuthorization() }
        case .denied, .restricted:
            openSettings()
        default:
            break
        }
        updateLocationStatus()
    }

    /// Runs `action` and waits for the authorization callback (or a timeout,
    /// because iOS silently ignores a second "Always" request).
    private func waitForLocationChange(timeout: TimeInterval = 120, _ action: @escaping () -> Void) async {
        let token = UUID()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            locationWaiter?.resume()
            locationWaiter = cont
            locationWaiterToken = token
            action()
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                if self.locationWaiterToken == token, let waiter = self.locationWaiter {
                    self.locationWaiter = nil
                    waiter.resume()
                }
            }
        }
    }

    private func updateLocationStatus() {
        switch locationManager.authorizationStatus {
        case .notDetermined: locationStatus = .notDetermined; locationAuthLevel = .notDetermined
        case .authorizedWhenInUse: locationStatus = .authorized; locationAuthLevel = .whenInUse
        case .authorizedAlways: locationStatus = .authorized; locationAuthLevel = .always
        case .denied: locationStatus = .denied; locationAuthLevel = .denied
        case .restricted: locationStatus = .restricted; locationAuthLevel = .restricted
        @unknown default: locationStatus = .unavailable; locationAuthLevel = .notDetermined
        }
    }

    // MARK: - Notifications

    func requestNotifications() async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .badge, .sound])
        } else if settings.authorizationStatus == .denied {
            openSettings()
        }
        await updateNotificationStatus()
    }

    private func updateNotificationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined: notificationStatus = .notDetermined
        case .denied: notificationStatus = .denied
        case .authorized, .provisional, .ephemeral: notificationStatus = .authorized
        @unknown default: notificationStatus = .unavailable
        }
    }

    // MARK: - Photos

    func requestPhotos() async {
        if PHPhotoLibrary.authorizationStatus(for: .readWrite) == .denied { openSettings(); return }
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        photoStatus = map(status)
    }

    // MARK: - Calendar & Reminders (iOS 17 full-access APIs)

    /// Last EventKit problem, shown under the Calendar/Reminders rows so failures aren't silent.
    @Published var eventKitNote: String?

    func requestCalendar() async {
        let before = EKEventStore.authorizationStatus(for: .event)
        if before == .denied || before == .writeOnly { openSettings(); return }
        if before != .fullAccess {
            do {
                // A fresh store per request: a long-lived one can miss the prompt's result.
                let granted = try await EKEventStore().requestFullAccessToEvents()
                eventKitNote = granted ? nil : "Calendar access wasn't granted. You can allow it in Settings › Apps › DAXMobile."
            } catch {
                eventKitNote = "Calendar request failed: \(error.localizedDescription)"
            }
        }
        calendarStatus = map(EKEventStore.authorizationStatus(for: .event))
    }

    func requestReminders() async {
        let before = EKEventStore.authorizationStatus(for: .reminder)
        if before == .denied || before == .writeOnly { openSettings(); return }
        if before != .fullAccess {
            do {
                let granted = try await EKEventStore().requestFullAccessToReminders()
                eventKitNote = granted ? nil : "Reminders access wasn't granted. You can allow it in Settings › Apps › DAXMobile."
            } catch {
                eventKitNote = "Reminders request failed: \(error.localizedDescription)"
            }
        }
        reminderStatus = map(EKEventStore.authorizationStatus(for: .reminder))
    }

    // MARK: - Contacts

    func requestContacts() async {
        if CNContactStore.authorizationStatus(for: .contacts) == .denied { openSettings(); return }
        _ = try? await contactStore.requestAccess(for: .contacts)
        contactsStatus = map(CNContactStore.authorizationStatus(for: .contacts))
    }

    // MARK: - Camera & Microphone

    func requestCamera() async {
        if AVCaptureDevice.authorizationStatus(for: .video) == .denied { openSettings(); return }
        _ = await AVCaptureDevice.requestAccess(for: .video)
        cameraStatus = map(AVCaptureDevice.authorizationStatus(for: .video))
    }

    func requestMicrophone() async {
        if AVAudioApplication.shared.recordPermission == .denied { openSettings(); return }
        _ = await AVAudioApplication.requestRecordPermission()
        microphoneStatus = map(AVAudioApplication.shared.recordPermission)
    }

    // MARK: - Speech

    func requestSpeech() async {
        if SFSpeechRecognizer.authorizationStatus() == .denied { openSettings(); return }
        let status = await withCheckedContinuation { (cont: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0) }
        }
        speechStatus = map(status)
    }

    // MARK: - Motion & Fitness

    func requestMotion() async {
        guard CMMotionActivityManager.isActivityAvailable() else { motionStatus = .unavailable; return }
        if CMMotionActivityManager.authorizationStatus() == .denied { openSettings(); return }
        let manager = motionManager
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            // Any query triggers the prompt the first time.
            manager.queryActivityStarting(from: Date().addingTimeInterval(-60), to: Date(), to: .main) { _, _ in
                cont.resume()
            }
        }
        motionStatus = map(CMMotionActivityManager.authorizationStatus())
    }

    // MARK: - Status mapping

    private func map(_ s: PHAuthorizationStatus) -> PermissionStatus {
        switch s {
        case .notDetermined: return .notDetermined
        case .restricted: return .restricted
        case .denied: return .denied
        case .authorized: return .authorized
        case .limited: return .limited
        @unknown default: return .unavailable
        }
    }

    private func map(_ s: EKAuthorizationStatus) -> PermissionStatus {
        switch s {
        case .notDetermined: return .notDetermined
        case .restricted: return .restricted
        case .denied: return .denied
        case .fullAccess: return .authorized
        case .writeOnly: return .limited
        @unknown default: return .unavailable
        }
    }

    private func map(_ s: CNAuthorizationStatus) -> PermissionStatus {
        switch s {
        case .notDetermined: return .notDetermined
        case .restricted: return .restricted
        case .denied: return .denied
        case .authorized: return .authorized
        default: return .limited   // .limited (iOS 18+) and any future cases
        }
    }

    private func map(_ s: AVAuthorizationStatus) -> PermissionStatus {
        switch s {
        case .notDetermined: return .notDetermined
        case .restricted: return .restricted
        case .denied: return .denied
        case .authorized: return .authorized
        @unknown default: return .unavailable
        }
    }

    private func map(_ s: AVAudioApplication.recordPermission) -> PermissionStatus {
        switch s {
        case .undetermined: return .notDetermined
        case .denied: return .denied
        case .granted: return .authorized
        @unknown default: return .unavailable
        }
    }

    private func map(_ s: SFSpeechRecognizerAuthorizationStatus) -> PermissionStatus {
        switch s {
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        case .restricted: return .restricted
        case .authorized: return .authorized
        @unknown default: return .unavailable
        }
    }

    private func map(_ s: CMAuthorizationStatus) -> PermissionStatus {
        switch s {
        case .notDetermined: return .notDetermined
        case .restricted: return .restricted
        case .denied: return .denied
        case .authorized: return .authorized
        @unknown default: return .unavailable
        }
    }
}

// MARK: - CLLocationManagerDelegate

extension PermissionsManager: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            self.updateLocationStatus()
            if let waiter = self.locationWaiter {
                self.locationWaiter = nil
                waiter.resume()
            }
        }
    }
}
