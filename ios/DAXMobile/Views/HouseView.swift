import SwiftUI

/// Home Assistant devices, grouped by area.
struct HouseView: View {
    @EnvironmentObject var app: DAXAppState
    @State private var selectedArea: String? = nil

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
    private static let other = "Other"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let error = app.homeError {
                    ConnectionBanner(message: error)
                }
                if let home = app.visibleHome {
                    areaPicker(home)
                    ForEach(sections(home), id: \.name) { section in
                        if selectedArea == nil { SectionHeader(section.name) }
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(section.entities) { entity in
                                EntityTile(entity: entity)
                            }
                        }
                    }
                } else if app.homeError == nil {
                    ContentUnavailableView {
                        Label("Home Assistant isn't connected", systemImage: "house.lodge")
                    } description: {
                        Text("Add HA_URL and HA_TOKEN to the gateway's .env file, then restart it.")
                    }
                    .padding(.top, 60)
                }
            }
            .padding()
        }
        .background(DAXTheme.background.ignoresSafeArea())
        .navigationTitle("House")
        .refreshable { await app.refresh() }
    }

    private func areaPicker(_ home: HomeResponse) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("All", selected: selectedArea == nil) { selectedArea = nil }
                ForEach(areaNames(home), id: \.self) { name in
                    chip(name, selected: selectedArea == name) { selectedArea = name }
                }
            }
        }
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(selected ? DAXTheme.accent : DAXTheme.card, in: Capsule())
                .foregroundStyle(selected ? Color.black : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private func areaNames(_ home: HomeResponse) -> [String] {
        var names = home.areas.map(\.name)
        if home.entities.contains(where: { $0.area == nil }) { names.append(Self.other) }
        return names
    }

    private struct AreaSection { let name: String; let entities: [HomeEntity] }

    private func sections(_ home: HomeResponse) -> [AreaSection] {
        areaNames(home)
            .filter { selectedArea == nil || selectedArea == $0 }
            .map { name in
                AreaSection(name: name, entities: home.entities
                    .filter { ($0.area ?? Self.other) == name }
                    .sorted { order($0) < order($1) })
            }
            .filter { !$0.entities.isEmpty }
    }

    /// Controls first, then climate, scenes, sensors.
    private func order(_ e: HomeEntity) -> String {
        let rank = ["light": 0, "switch": 1, "fan": 1, "input_boolean": 1, "cover": 2, "lock": 2,
                    "climate": 3, "scene": 4, "script": 4, "binary_sensor": 5, "sensor": 6][e.domain] ?? 7
        return "\(rank)\(e.name.lowercased())"
    }
}

// MARK: - Tiles

struct EntityTile: View {
    @EnvironmentObject var app: DAXAppState
    let entity: HomeEntity

    private var busy: Bool { app.busyEntities.contains(entity.entityId) }

    var body: some View {
        Group {
            switch entity.domain {
            case "climate": ClimateTile(entity: entity)
            default: standardTile
            }
        }
        .frame(maxWidth: .infinity, minHeight: 104, alignment: .topLeading)
        .padding(14)
        .background(background, in: RoundedRectangle(cornerRadius: 18))
        .overlay(alignment: .topTrailing) {
            if busy { ProgressView().padding(10) }
        }
        .opacity(entity.isUnavailable ? 0.45 : 1)
    }

    private var background: Color {
        guard isActive else { return DAXTheme.card }
        return tint.opacity(0.22)
    }

    /// "Active" means worth highlighting: a light on, a door open, a lock unlocked.
    private var isActive: Bool {
        switch entity.domain {
        case "sensor", "scene", "script": return false
        case "binary_sensor": return entity.state == "on"
        default: return entity.isOn
        }
    }

    private var tint: Color {
        switch entity.domain {
        case "light": return .yellow
        case "lock", "cover", "binary_sensor": return .orange
        case "fan": return DAXTheme.accent
        default: return .green
        }
    }

    private var standardTile: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: icon)
                    .font(.title2)
                    .foregroundStyle(isActive ? tint : .secondary)
                    .frame(height: 28)
                Spacer()
                trailingControl
            }
            Spacer(minLength: 0)
            Text(entity.name).font(.subheadline.weight(.semibold)).lineLimit(2)
            Text(stateText).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .contentShape(Rectangle())
        .onTapGesture { Task { await primaryAction() } }
        .contextMenu { contextActions }
    }

    @ViewBuilder
    private var trailingControl: some View {
        switch entity.domain {
        case "light", "switch", "fan", "input_boolean":
            Image(systemName: entity.isOn ? "power.circle.fill" : "power.circle")
                .font(.title3)
                .foregroundStyle(entity.isOn ? tint : .secondary)
        case "scene", "script":
            Image(systemName: "play.circle.fill").font(.title3).foregroundStyle(DAXTheme.accent)
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var contextActions: some View {
        switch entity.domain {
        case "light":
            ForEach([25, 50, 75, 100], id: \.self) { pct in
                Button("\(pct)% brightness") { Task { await app.perform(entity, action: "turn_on", value: Double(pct)) } }
            }
            Button("Turn off") { Task { await app.perform(entity, action: "turn_off") } }
        case "cover":
            Button("Open", systemImage: "arrow.up") { Task { await app.perform(entity, action: "open") } }
            Button("Close", systemImage: "arrow.down") { Task { await app.perform(entity, action: "close") } }
            Button("Stop", systemImage: "stop") { Task { await app.perform(entity, action: "stop") } }
        default:
            EmptyView()
        }
    }

    private func primaryAction() async {
        switch entity.domain {
        case "light", "switch", "fan", "input_boolean":
            await app.perform(entity, action: "toggle")
        case "lock":
            await app.perform(entity, action: entity.state == "locked" ? "unlock" : "lock")
        case "cover":
            await app.perform(entity, action: entity.isOn ? "close" : "open")
        case "scene":
            await app.perform(entity, action: "activate")
        case "script":
            await app.perform(entity, action: "run")
        default:
            break
        }
    }

    private var icon: String {
        switch entity.domain {
        case "light": return entity.isOn ? "lightbulb.fill" : "lightbulb"
        case "switch", "input_boolean": return "poweroutlet.type.b.fill"
        case "fan": return "fan.fill"
        case "lock": return entity.state == "locked" ? "lock.fill" : "lock.open.fill"
        case "cover":
            return entity.deviceClass == "garage"
                ? (entity.isOn ? "door.garage.open" : "door.garage.closed")
                : (entity.isOn ? "blinds.horizontal.open" : "blinds.horizontal.closed")
        case "scene": return "sparkles"
        case "script": return "scroll"
        case "binary_sensor":
            switch entity.deviceClass {
            case "door": return entity.state == "on" ? "door.left.hand.open" : "door.left.hand.closed"
            case "window": return entity.state == "on" ? "window.vertical.open" : "window.vertical.closed"
            case "garage_door": return entity.state == "on" ? "door.garage.open" : "door.garage.closed"
            case "motion", "occupancy", "presence": return entity.state == "on" ? "figure.walk.motion" : "figure.stand"
            case "smoke", "gas", "carbon_monoxide": return "smoke.fill"
            case "moisture": return "drop.fill"
            default: return "sensor.fill"
            }
        case "sensor":
            switch entity.deviceClass {
            case "temperature": return "thermometer.medium"
            case "humidity": return "humidity.fill"
            case "power", "energy": return "bolt.fill"
            case "battery": return "battery.75percent"
            case "illuminance": return "sun.max.fill"
            default: return "gauge.medium"
            }
        default: return "circle"
        }
    }

    private var stateText: String {
        if entity.isUnavailable { return "Unavailable" }
        switch entity.domain {
        case "light":
            if entity.isOn, let pct = entity.brightnessPct { return "On · \(pct)%" }
            return entity.isOn ? "On" : "Off"
        case "switch", "fan", "input_boolean": return entity.isOn ? "On" : "Off"
        case "lock": return entity.state.capitalized
        case "cover": return entity.state.capitalized
        case "scene": return "Tap to activate"
        case "script": return "Tap to run"
        case "binary_sensor":
            let on = entity.state == "on"
            switch entity.deviceClass {
            case "door", "window", "garage_door", "opening": return on ? "Open" : "Closed"
            case "motion", "occupancy", "presence": return on ? "Detected" : "Clear"
            case "smoke", "gas", "carbon_monoxide", "moisture": return on ? "Alert!" : "OK"
            default: return on ? "On" : "Off"
            }
        case "sensor":
            if let unit = entity.unit { return "\(entity.state) \(unit)" }
            return entity.state
        default: return entity.state
        }
    }
}

struct ClimateTile: View {
    @EnvironmentObject var app: DAXAppState
    let entity: HomeEntity

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "thermometer.medium")
                    .font(.title2)
                    .foregroundStyle(entity.hvacAction == "heating" ? .orange : entity.hvacAction == "cooling" ? DAXTheme.accent : .secondary)
                Spacer()
                Text(entity.hvacAction?.capitalized ?? entity.state.capitalized)
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Text(entity.name).font(.subheadline.weight(.semibold)).lineLimit(1)
            if let current = entity.currentTemperature {
                Text("\(current, specifier: "%.1f")°").font(.title2.weight(.semibold)).monospacedDigit()
            }
            if let target = entity.targetTemperature {
                HStack(spacing: 10) {
                    stepButton("minus", target - 0.5)
                    Text("Set \(target, specifier: "%.1f")°").font(.caption).monospacedDigit()
                    stepButton("plus", target + 0.5)
                }
            }
        }
    }

    private func stepButton(_ symbol: String, _ value: Double) -> some View {
        Button {
            Task { await app.perform(entity, action: "set_temperature", value: value) }
        } label: {
            Image(systemName: "\(symbol).circle.fill").font(.title3)
        }
        .buttonStyle(.plain)
        .foregroundStyle(DAXTheme.accent)
    }
}
