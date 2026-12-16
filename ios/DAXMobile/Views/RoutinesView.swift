import SwiftUI

/// Something DAX does on its own. Every routine can be switched off and keeps a log.
struct Routine: Codable, Identifiable, Hashable {
    let id: String
    var name: String
    var detail: String
    var trigger: String
    var icon: String
    var enabled: Bool
    var runsOnPhone = false
    var log: [RoutineRun] = []
}

struct RoutineRun: Codable, Hashable {
    let date: Date
    let summary: String
}

struct RoutinesView: View {
    @EnvironmentObject var app: DAXAppState

    var body: some View {
        List {
            Section {
                ForEach(app.routines) { routine in
                    NavigationLink(value: routine) {
                        HStack(spacing: 12) {
                            Image(systemName: routine.icon)
                                .font(.title3)
                                .foregroundStyle(routine.enabled ? DAXTheme.accent : .secondary)
                                .frame(width: 30)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(routine.name)
                                Text(routine.trigger).font(.caption).foregroundStyle(.secondary)
                                if let last = routine.log.first {
                                    Text("Last: \(last.date.formatted(.relative(presentation: .named)))")
                                        .font(.caption2).foregroundStyle(.tertiary)
                                }
                            }
                            Spacer()
                            Toggle("", isOn: Binding(get: { routine.enabled }, set: { app.setRoutine(routine, enabled: $0) }))
                                .labelsHidden()
                        }
                    }
                }
            } footer: {
                Text("Everything DAX does by itself is listed here. Switch any routine off and it stops immediately.")
            }
        }
        .navigationTitle("Routines")
        .navigationDestination(for: Routine.self) { RoutineDetailView(routineID: $0.id) }
    }
}

struct RoutineDetailView: View {
    @EnvironmentObject var app: DAXAppState
    let routineID: String

    var body: some View {
        if let routine = app.routines.first(where: { $0.id == routineID }) {
            List {
                Section {
                    Toggle("On", isOn: Binding(get: { routine.enabled }, set: { app.setRoutine(routine, enabled: $0) }))
                    LabeledContent("When", value: routine.trigger)
                    LabeledContent("Runs on", value: routine.runsOnPhone ? "This iPhone" : "DAX gateway")
                } footer: {
                    Text(routine.detail)
                }
                Section("Activity") {
                    if routine.log.isEmpty {
                        Text("Hasn't run yet.").foregroundStyle(.secondary)
                    }
                    ForEach(routine.log, id: \.self) { run in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(run.summary).font(.subheadline)
                            Text(run.date.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle(routine.name)
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
