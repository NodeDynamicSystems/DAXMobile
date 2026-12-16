import SwiftUI
import PhotosUI
import CoreImage.CIFilterBuiltins

// MARK: - Models

struct DAXUser: Codable, Identifiable, Hashable {
    var id = UUID().uuidString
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
    var devices: Int? = nil          // signed-in phones (from the gateway)
    var deletion: DeletionRequest? = nil

    struct DeletionRequest: Codable, Hashable {
        var requestedAt: Date
        var purgeAfter: Date
        var hold = false
        var holdReason: String? = nil

        enum CodingKeys: String, CodingKey {
            case hold
            case requestedAt = "requested_at", purgeAfter = "purge_after", holdReason = "hold_reason"
        }
    }

    // Spelled out (snake_case) because the gateway uses these names and the API client
    // decodes people without key conversion, so permission keys stay exactly as written.
    enum CodingKeys: String, CodingKey {
        case id, role, photo, permissions, schedule, active, devices, deletion
        case firstName = "first_name", lastName = "last_name", photoSource = "photo_source"
        case faceEnrolled = "face_enrolled", createdAt = "created_at", lastSeen = "last_seen"
    }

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

    static let managePeople = "people.manage"
    static let emergencySignout = "owner.emergency_signout"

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

    enum CodingKeys: String, CodingKey {
        case days, startMinutes = "start_minutes", endMinutes = "end_minutes"
    }

    func contains(_ date: Date = Date()) -> Bool {
        let parts = Calendar.current.dateComponents([.weekday, .hour, .minute], from: date)
        let minutes = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        return days.contains(parts.weekday ?? 0) && minutes >= startMinutes && minutes < endMinutes
    }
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
                            if user.role != .owner, app.actingAsOwner || (user.role != .admin && user.id != app.actingUser?.id) {
                                Button("Remove", role: .destructive) { app.removePerson(user) }
                            }
                        }
                }
            } footer: {
                Text("While your server is offline, people and permissions are saved on this iPhone. Once it's back, the gateway stores them and enforces them for every device, so a modified app can't get around them.")
            }
        }
        .safeAreaInset(edge: .bottom) {
            NavigationLink { ConnectionMethodView() } label: {
                Label("How people connect: \(ConnectionMethod.current.title)", systemImage: "network")
                    .font(.footnote).padding(10).frame(maxWidth: .infinity)
                    .background(.regularMaterial, in: Capsule())
            }
            .padding(.horizontal).padding(.bottom, 6)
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
                    if let deletion = user.deletion {
                        Text(deletion.hold ? "On hold" : "Leaving").font(.caption2.bold()).foregroundStyle(.red)
                    } else if !user.active {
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
    @State private var showInvite = false

    private var isOwner: Bool { user.role == .owner }
    /// A people manager (not the owner) can look at admins but not change them.
    private var readOnly: Bool { !app.actingAsOwner && (user.role == .owner || user.role == .admin) }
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

            if readOnly {
                Section {
                    Label("Only the owner can change admins.", systemImage: "lock.fill").foregroundStyle(.secondary)
                }
            }
            if let deletion = user.deletion, app.actingAsOwner {
                DeletionSection(user: $user, deletion: deletion)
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
                        ForEach(DAXUser.Role.allCases.filter { $0 != .owner && ($0 != .admin || app.actingAsOwner || user.role == .admin) }) {
                            Text($0.title).tag($0)
                        }
                    }
                    if user.role == .admin && app.actingAsOwner {
                        Toggle(isOn: Binding(
                            get: { user.permissions[DAXUser.managePeople] ?? false },
                            set: { user.permissions[DAXUser.managePeople] = $0 })) {
                            Label("Can manage people", systemImage: "person.2.badge.gearshape.fill")
                        }
                        Toggle(isOn: Binding(
                            get: { user.permissions[DAXUser.emergencySignout] ?? false },
                            set: { user.permissions[DAXUser.emergencySignout] = $0 })) {
                            Label("Can sign out my devices in an emergency", systemImage: "exclamationmark.shield.fill")
                        }
                    }
                } footer: {
                    Text(user.role == .admin
                         ? "Everything except managing people. Turn on Can manage people to let them add, invite and change members and guests. The emergency switch lets them sign out your phone if it's lost, and you're alerted when they do. Only you can change admins."
                         : user.role.summary)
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
                    Button {
                        app.savePerson(user)
                        showInvite = true
                    } label: {
                        Label("Invite to DAXMobile", systemImage: "qrcode")
                    }
                    .disabled(user.firstName.trimmingCharacters(in: .whitespaces).isEmpty)
                    if let devices = user.devices, devices > 0 {
                        LabeledContent("Signed-in devices", value: "\(devices)")
                        Button("Sign out on all devices", role: .destructive) {
                            Task { await app.signOutEverywhere(user) }
                        }
                    }
                } header: {
                    Text("Sign-in")
                } footer: {
                    Text("They open the invite on their phone (or scan the QR code with the Camera app) and sign in once. Their app then shows only what you allowed above.")
                }

                Section {
                    Toggle("Access active", isOn: $user.active)
                } footer: {
                    Text("Turn off to suspend everything for this person without deleting them. They're signed out immediately.")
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
        .disabled(readOnly)
        .navigationTitle(isNew ? "Add person" : user.fullName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    app.savePerson(user)
                    dismiss()
                }
                .disabled(readOnly || user.firstName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .confirmationDialog("Remove \(user.fullName)?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                app.removePerson(user)
                dismiss()
            }
        } message: {
            Text("They lose access immediately. Their inbox, lists and face data stay on your server for 180 days, then are deleted, unless you put them on hold.")
        }
        .sheet(isPresented: $showInvite) {
            NavigationStack { InviteView(user: user) }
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
        let manages = user.permissions[DAXUser.managePeople]
        let emergency = user.permissions[DAXUser.emergencySignout]
        user.role = role
        if role != .custom { user.permissions = app.presetPermissions(for: role) }
        if role == .admin, let manages { user.permissions[DAXUser.managePeople] = manages }
        if role == .admin, let emergency { user.permissions[DAXUser.emergencySignout] = emergency }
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


extension DAXUser {
    /// Tolerant decoding: the gateway leaves out app-only fields like createdAt.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        firstName = (try? c.decode(String.self, forKey: .firstName)) ?? ""
        lastName = (try? c.decode(String.self, forKey: .lastName)) ?? ""
        role = (try? c.decode(Role.self, forKey: .role)) ?? .member
        photo = try? c.decode(Data.self, forKey: .photo)
        photoSource = try? c.decode(String.self, forKey: .photoSource)
        faceEnrolled = (try? c.decode(Bool.self, forKey: .faceEnrolled)) ?? false
        permissions = (try? c.decode([String: Bool].self, forKey: .permissions)) ?? [:]
        schedule = try? c.decode(AccessSchedule.self, forKey: .schedule)
        active = (try? c.decode(Bool.self, forKey: .active)) ?? true
        createdAt = (try? c.decode(Date.self, forKey: .createdAt)) ?? Date()
        lastSeen = try? c.decode(Date.self, forKey: .lastSeen)
        devices = try? c.decode(Int.self, forKey: .devices)
    }
}

/// What the gateway says about whoever is signed in on this phone.
struct MeResponse: Decodable {
    let user: DAXUser
    let isOwner: Bool
    let withinSchedule: Bool
    let canManagePeople: Bool?
    let usingMasterKey: Bool?
    let canEmergencySignout: Bool?
    enum CodingKeys: String, CodingKey {
        case user, isOwner = "is_owner", withinSchedule = "within_schedule", canManagePeople = "can_manage_people"
        case usingMasterKey = "using_master_key", canEmergencySignout = "can_emergency_signout"
    }
}

struct UsersResponse: Decodable { let users: [DAXUser] }

struct InviteResponse: Decodable {
    let code: String
    let expiresAt: Date
    enum CodingKeys: String, CodingKey { case code, expiresAt = "expires_at" }
}

struct RedeemResponse: Decodable { let token: String; let user: DAXUser }


// MARK: - Invite

struct InviteView: View {
    @EnvironmentObject var app: DAXAppState
    @Environment(\.dismiss) private var dismiss
    let user: DAXUser
    @State private var invite: (code: String, link: URL, expires: Date)?
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                if let invite {
                    Text("Invite \(user.firstName)").font(.title2.bold())
                    QRCodeView(text: invite.link.absoluteString)
                        .frame(width: 220, height: 220)
                        .padding(12)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
                    Text(formatted(invite.code))
                        .font(.system(.title2, design: .monospaced).weight(.semibold))
                        .textSelection(.enabled)
                    Text("Single use · expires \(invite.expires.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                    ShareLink(item: invite.link, message: Text(ConnectionMethod.current.shareMessage)) {
                        Label("Share invite", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)

                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(ConnectionMethod.current.allSteps.enumerated()), id: \.offset) { index, text in
                            InviteStep(number: index + 1, text: text)
                        }
                        Text("Connecting with \(ConnectionMethod.current.title). Change this in People & Access.")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .font(.footnote)
                    .padding()
                    .background(DAXTheme.card, in: RoundedRectangle(cornerRadius: 14))
                } else if let error {
                    ContentUnavailableView("Couldn't create the invite", systemImage: "exclamationmark.triangle",
                                           description: Text(error))
                } else {
                    ProgressView("Creating invite…").padding(.top, 60)
                }
            }
            .padding()
        }
        .navigationTitle("Invite")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Done") { dismiss() } }
        .task {
            do { invite = try await app.makeInvite(for: user) } catch { self.error = error.localizedDescription }
        }
    }

    private func formatted(_ code: String) -> String {
        code.count == 10 ? "\(code.prefix(5))-\(code.suffix(5))" : code
    }
}

struct QRCodeView: View {
    let text: String

    var body: some View {
        if let image = Self.make(text) {
            Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
        }
    }

    static func make(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// Someone asked for their data to be deleted (or was removed): it's kept for 180 days first.
private struct DeletionSection: View {
    @EnvironmentObject private var app: DAXAppState
    @Binding var user: DAXUser
    let deletion: DAXUser.DeletionRequest
    @State private var reason = ""
    @State private var confirmRestore = false

    var body: some View {
        Section {
            LabeledContent("Requested", value: deletion.requestedAt.formatted(date: .abbreviated, time: .omitted))
            LabeledContent(deletion.hold ? "Deletion" : "Deleted on",
                           value: deletion.hold ? "On hold" : deletion.purgeAfter.formatted(date: .abbreviated, time: .omitted))
            Toggle("Keep their data (hold)", isOn: Binding(
                get: { user.deletion?.hold ?? false },
                set: { on in Task { await app.setDeletionHold(on, reason: reason, for: user) ; sync() } }))
            if user.deletion?.hold == true {
                TextField("Reason, e.g. legal request", text: $reason)
                    .onSubmit { Task { await app.setDeletionHold(true, reason: reason, for: user); sync() } }
            }
            Button("Restore \(user.firstName)") { confirmRestore = true }
        } header: {
            Text("Data deletion")
        } footer: {
            Text("Their access ended when they asked. Their inbox, lists, errands and presence are deleted 180 days later; the activity log keeps what happened without their name. A hold keeps everything until you lift it.")
        }
        .onAppear { reason = deletion.holdReason ?? "" }
        .confirmationDialog("Restore \(user.firstName)?", isPresented: $confirmRestore, titleVisibility: .visible) {
            Button("Restore") { Task { await app.cancelDeletion(for: user); sync() } }
        } message: {
            Text("Cancels the deletion. Their access stays off until you turn it back on and send a new invite.")
        }
    }

    private func sync() {
        if let fresh = app.people.first(where: { $0.id == user.id }) { user.deletion = fresh.deletion }
    }
}
