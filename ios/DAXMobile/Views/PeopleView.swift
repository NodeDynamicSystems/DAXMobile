import SwiftUI
import PhotosUI

// MARK: - Models

struct DAXUser: Codable, Identifiable, Hashable {
    var id = UUID()
    var firstName: String
    var lastName: String
    var role: Role = .member
    var photo: Data? = nil
    var photoSource: String? = nil      // "DAX terminal" or "Photo library"
    var faceEnrolled = false
    var permissions: [String: Bool] = [:]
    var schedule: AccessSchedule? = nil
    var active = true
    var createdAt = Date()
    var lastSeen: Date? = nil

    enum Role: String, Codable, CaseIterable, Identifiable {
        case owner, admin, member, guest, custom
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
        var summary: String {
            switch self {
            case .owner: return "Everything, including people and permissions"
            case .admin: return "Everything except managing people"
            case .member: return "House, cameras, lists, Ask DAX and Inbox"
            case .guest: return "Only the doors you choose, on a schedule"
            case .custom: return "Exactly the switches below"
            }
        }
    }

    var fullName: String { "\(firstName) \(lastName)".trimmingCharacters(in: .whitespaces) }
    var initials: String { "\(firstName.prefix(1))\(lastName.prefix(1))".uppercased() }

    func allows(_ resource: AccessResource) -> Bool {
        if role == .owner { return true }
        return permissions[resource.id] ?? false
    }
}

struct AccessSchedule: Codable, Hashable {
    var days: Set<Int> = [1, 2, 3, 4, 5, 6, 7]      // Calendar weekday numbers, 1 = Sunday
    var startMinutes = 8 * 60
    var endMinutes = 20 * 60
}

/// One thing a person can be allowed to see or use.
struct AccessResource: Identifiable, Hashable {
    let id: String
    let name: String
    let group: String
    let icon: String
}

// MARK: - People list

struct PeopleView: View {
    @EnvironmentObject var app: DAXAppState
    @State private var editing: DAXUser?

    var body: some View {
        List {
            Section {
                ForEach(app.people) { user in
                    Button { editing = user } label: { PersonRow(user: user) }
                        .buttonStyle(.plain)
                        .swipeActions {
                            if user.role != .owner {
                                Button("Remove", role: .destructive) { app.removePerson(user) }
                            }
                        }
                }
            } footer: {
                Text("While your server is offline, people and permissions are saved on this iPhone. Once it's back, the gateway stores them and enforces them for every device, so a modified app can't get around them.")
            }
        }
        .navigationTitle("People & Access")
        .toolbar {
            Button {
                editing = DAXUser(firstName: "", lastName: "", role: .member,
                                  permissions: app.presetPermissions(for: .member))
            } label: { Image(systemName: "person.badge.plus") }
                .accessibilityLabel("Add person")
        }
        .sheet(item: $editing) { user in
            NavigationStack { PersonEditorView(user: user) }
        }
    }
}

struct PersonRow: View {
    let user: DAXUser

    var body: some View {
        HStack(spacing: 12) {
            Avatar(user: user, size: 48)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(user.fullName.isEmpty ? "New person" : user.fullName).font(.body.weight(.semibold))
                    if !user.active {
                        Text("Suspended").font(.caption2.bold()).foregroundStyle(.orange)
                    }
                }
                HStack(spacing: 8) {
                    Text(user.role.title).font(.caption).foregroundStyle(.secondary)
                    if user.faceEnrolled {
                        Image(systemName: "faceid").font(.caption).foregroundStyle(.green)
                            .accessibilityLabel("Face enrolled")
                    }
                    if user.schedule != nil {
                        Image(systemName: "clock").font(.caption).foregroundStyle(.secondary)
                            .accessibilityLabel("Has a schedule")
                    }
                }
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
    }
}

struct Avatar: View {
    let user: DAXUser
    let size: CGFloat

    var body: some View {
        Group {
            if let data = user.photo, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    DAXTheme.accent.opacity(0.25)
                    Text(user.initials.isEmpty ? "?" : user.initials)
                        .font(.system(size: size * 0.38, weight: .semibold, design: .rounded))
                        .foregroundStyle(DAXTheme.accent)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}

// MARK: - Editor

struct PersonEditorView: View {
    @EnvironmentObject var app: DAXAppState
    @Environment(\.dismiss) private var dismiss
    @State var user: DAXUser
    @State private var photoItem: PhotosPickerItem?
    @State private var confirmRemove = false

    private var isOwner: Bool { user.role == .owner }
    private var isNew: Bool { !app.people.contains { $0.id == user.id } }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 10) {
                    Avatar(user: user, size: 96)
                    if let source = user.photoSource {
                        Text("Photo from \(source)").font(.caption).foregroundStyle(.secondary)
                    }
                    PhotosPicker(selection: $photoItem, matching: .images) {
                        Text(user.photo == nil ? "Add photo" : "Change photo")
                    }
                    .font(.subheadline)
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }

            Section("Name") {
                TextField("First name", text: $user.firstName).textContentType(.givenName)
                TextField("Last name", text: $user.lastName).textContentType(.familyName)
            }

            Section {
                HStack {
                    Label("Face recognition", systemImage: "faceid")
                    Spacer()
                    Text(user.faceEnrolled ? "Enrolled" : "Not enrolled")
                        .foregroundStyle(user.faceEnrolled ? .green : .secondary)
                }
            } footer: {
                Text("People register their face at a DAX terminal in your home, with their consent. The enrollment photo becomes their profile picture. Face data stays on your server. For doors and locks, DAX also asks for their phone or a PIN, because a face alone can be fooled.")
            }

            if !isOwner {
                Section {
                    Picker("Role", selection: Binding(get: { user.role }, set: applyRole)) {
                        ForEach(DAXUser.Role.allCases.filter { $0 != .owner }) { Text($0.title).tag($0) }
                    }
                } footer: {
                    Text(user.role.summary)
                }

                ForEach(app.accessGroups, id: \.self) { group in
                    let resources = app.accessResources.filter { $0.group == group }
                    Section {
                        ForEach(resources) { resource in
                            Toggle(isOn: binding(for: resource)) {
                                Label(resource.name, systemImage: resource.icon)
                            }
                        }
                    } header: {
                        HStack {
                            Text(group)
                            Spacer()
                            Button(resources.allSatisfy { user.allows($0) } ? "None" : "All") {
                                let allOn = resources.allSatisfy { user.allows($0) }
                                for r in resources { user.permissions[r.id] = !allOn }
                                user.role = .custom
                            }
                            .font(.caption)
                        }
                    }
                }

                Section {
                    Toggle("Only at certain times", isOn: Binding(
                        get: { user.schedule != nil },
                        set: { user.schedule = $0 ? AccessSchedule() : nil }))
                    if let schedule = user.schedule {
                        ScheduleEditor(schedule: Binding(get: { schedule }, set: { user.schedule = $0 }))
                    }
                } header: {
                    Text("Schedule")
                } footer: {
                    Text("Outside these times, doors and locks are off for this person. Everything else follows the switches above.")
                }

                Section {
                    Toggle("Access active", isOn: $user.active)
                } footer: {
                    Text("Turn off to suspend everything for this person without deleting them.")
                }

                if !isNew {
                    Section {
                        Button("Remove \(user.firstName.isEmpty ? "person" : user.firstName)", role: .destructive) {
                            confirmRemove = true
                        }
                    }
                }
            } else {
                Section {
                    Label("You're the owner: full access to everything.", systemImage: "crown.fill")
                }
            }
        }
        .navigationTitle(isNew ? "Add person" : user.fullName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    app.savePerson(user)
                    dismiss()
                }
                .disabled(user.firstName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .confirmationDialog("Remove \(user.fullName)?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                app.removePerson(user)
                dismiss()
            }
        } message: {
            Text("They lose access immediately. Their face data is deleted from your server.")
        }
        .onChange(of: photoItem) { _, item in
            Task {
                guard let data = try? await item?.loadTransferable(type: Data.self),
                      let image = UIImage(data: data) else { return }
                user.photo = image.squareThumbnail(side: 400).jpegData(compressionQuality: 0.8)
                user.photoSource = "Photo library"
            }
        }
    }

    private func binding(for resource: AccessResource) -> Binding<Bool> {
        Binding(
            get: { user.allows(resource) },
            set: { value in
                user.permissions[resource.id] = value
                user.role = .custom
            })
    }

    private func applyRole(_ role: DAXUser.Role) {
        user.role = role
        if role != .custom { user.permissions = app.presetPermissions(for: role) }
        if role == .guest && user.schedule == nil { user.schedule = AccessSchedule() }
    }
}

struct ScheduleEditor: View {
    @Binding var schedule: AccessSchedule
    private let symbols = Calendar.current.veryShortWeekdaySymbols

    var body: some View {
        HStack {
            ForEach(1...7, id: \.self) { day in
                let on = schedule.days.contains(day)
                Text(symbols[day - 1])
                    .font(.caption.bold())
                    .frame(width: 32, height: 32)
                    .background(on ? DAXTheme.accent : DAXTheme.card, in: Circle())
                    .foregroundStyle(on ? Color.black : Color.secondary)
                    .onTapGesture {
                        if on { schedule.days.remove(day) } else { schedule.days.insert(day) }
                    }
            }
        }
        .frame(maxWidth: .infinity)
        DatePicker("From", selection: time(\.startMinutes), displayedComponents: .hourAndMinute)
        DatePicker("Until", selection: time(\.endMinutes), displayedComponents: .hourAndMinute)
    }

    private func time(_ keyPath: WritableKeyPath<AccessSchedule, Int>) -> Binding<Date> {
        Binding(
            get: { Calendar.current.startOfDay(for: Date()).addingTimeInterval(Double(schedule[keyPath: keyPath]) * 60) },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                schedule[keyPath: keyPath] = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            })
    }
}

extension UIImage {
    func squareThumbnail(side: CGFloat) -> UIImage {
        let edge = min(size.width, size.height)
        let crop = CGRect(x: (size.width - edge) / 2, y: (size.height - edge) / 2, width: edge, height: edge)
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side))
        return renderer.image { _ in
            draw(in: CGRect(x: -crop.minX * side / edge, y: -crop.minY * side / edge,
                            width: size.width * side / edge, height: size.height * side / edge))
        }
    }
}
