import Foundation
import CoreLocation
import EventKit

/// Builds the snapshot of on-device context that goes along with each Ask DAX request.
/// Only sends what the user has both permitted in iOS and enabled in Settings.
@MainActor
final class ContextProvider: NSObject, CLLocationManagerDelegate {
    static let shareLocationKey = "dax.context.shareLocation"
    static let shareCalendarKey = "dax.context.shareCalendar"

    private let locationManager = CLLocationManager()
    private let eventStore = EKEventStore()
    private var locationContinuation: CheckedContinuation<CLLocation?, Never>?

    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        UserDefaults.standard.register(defaults: [
            Self.shareLocationKey: true,
            Self.shareCalendarKey: true,
        ])
    }

    func snapshot() async -> DeviceContext {
        let iso = ISO8601DateFormatter()
        iso.timeZone = .current
        var context = DeviceContext(now: iso.string(from: Date()), timezone: TimeZone.current.identifier)

        let defaults = UserDefaults.standard
        if defaults.bool(forKey: Self.shareLocationKey), let loc = await currentLocation() {
            let place = await placeName(for: loc)
            context.location = .init(latitude: loc.coordinate.latitude,
                                     longitude: loc.coordinate.longitude,
                                     accuracyM: loc.horizontalAccuracy,
                                     placeName: place)
        }
        if defaults.bool(forKey: Self.shareCalendarKey) {
            context.upcomingEvents = upcomingEvents(iso: iso)
            context.openReminders = await openReminders()
        }
        return context
    }

    // MARK: Location

    private func currentLocation() async -> CLLocation? {
        let status = locationManager.authorizationStatus
        guard status == .authorizedAlways || status == .authorizedWhenInUse else { return nil }
        if let recent = locationManager.location, recent.timestamp.timeIntervalSinceNow > -300 {
            return recent
        }
        // Only one request in flight at a time.
        if locationContinuation != nil { return locationManager.location }
        return await withCheckedContinuation { cont in
            locationContinuation = cont
            locationManager.requestLocation()
            // Don't let a slow GPS fix hold up the chat.
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                self.finishLocation(self.locationManager.location)
            }
        }
    }

    private func finishLocation(_ location: CLLocation?) {
        locationContinuation?.resume(returning: location)
        locationContinuation = nil
    }

    private func placeName(for location: CLLocation) async -> String? {
        guard let mark = try? await CLGeocoder().reverseGeocodeLocation(location).first else { return nil }
        return [mark.name, mark.locality, mark.administrativeArea, mark.country]
            .compactMap { $0 }
            .joined(separator: ", ")
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let last = locations.last
        Task { @MainActor in self.finishLocation(last) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.finishLocation(nil) }
    }

    // MARK: Calendar & reminders

    private func upcomingEvents(iso: ISO8601DateFormatter) -> [DeviceContext.Event]? {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return nil }
        let start = Calendar.current.startOfDay(for: Date())
        let end = Date().addingTimeInterval(3 * 24 * 3600)
        let predicate = eventStore.predicateForEvents(withStart: start, end: end, calendars: nil)
        return eventStore.events(matching: predicate)
            .sorted { $0.startDate < $1.startDate }
            .prefix(40)
            .map { event in
                DeviceContext.Event(title: event.title ?? "(untitled)",
                                    start: iso.string(from: event.startDate),
                                    end: iso.string(from: event.endDate),
                                    location: event.location,
                                    allDay: event.isAllDay)
            }
    }

    private func openReminders() async -> [String]? {
        guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess else { return nil }
        let predicate = eventStore.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        let store = eventStore
        return await withCheckedContinuation { cont in
            store.fetchReminders(matching: predicate) { reminders in
                let titles = (reminders ?? []).prefix(40).map { reminder -> String in
                    var text = reminder.title ?? "(untitled)"
                    if let due = reminder.dueDateComponents?.date {
                        text += " (due \(due.formatted(date: .abbreviated, time: .shortened)))"
                    }
                    return text
                }
                cont.resume(returning: Array(titles))
            }
        }
    }
}
