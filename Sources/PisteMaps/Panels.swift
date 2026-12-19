import SwiftUI

struct BottomSheet: View {
    @ObservedObject var model: Model

    var body: some View {
        Group {
            if model.navigating { NavigationCard(model: model) }
            else if model.picking == .destination, let p = model.selected { PlaceCard(model: model, place: p) }
            else if model.picking == .destination, model.to != nil { RouteCard(model: model) }
            else { SearchCard(model: model) }
        }
        .sheet(item: $model.panel) { panel in
            switch panel {
            case .status: StatusList(model: model)
            case .settings: SettingsView(model: model)
            case .sos: EmergencyView(model: model)
            }
        }
    }
}

struct SearchCard: View {
    @ObservedObject var model: Model
    @FocusState private var typing: Bool

    var prompt: String {
        switch model.picking {
        case .destination: return model.from.map { "Where to from \($0.name)?" } ?? "Where to?"
        case .start: return "Start from…"
        case .home: return "Where are you staying?"
        case .testLocation: return "Put me at…"
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(prompt, text: $model.query).focused($typing).autocorrectionDisabled().submitLabel(.search)
                if model.picking != .destination || !model.query.isEmpty {
                    Button { model.query = ""; model.picking = .destination; typing = false } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .accessibilityLabel("Cancel")
                }
            }
            .padding(12)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
            .padding([.horizontal, .top])

            List {
                if !model.query.isEmpty {
                    ForEach(model.results) { p in row(p) { typing = false; model.pick(p) } }
                    if model.results.isEmpty { Text("Nothing found. Try a lift, piste or restaurant name.").foregroundStyle(.secondary) }
                } else {
                    if model.picking == .destination {
                        quick
                        if model.from != nil { Button("Start from my location instead") { model.from = nil } }
                    }
                    if !model.recents.isEmpty {
                        Section("Recent") { ForEach(model.recents) { p in row(p) { model.pick(p) } } }
                    }
                    if model.picking == .destination { footer }
                }
            }
            .listStyle(.plain)
        }
        .onChange(of: typing) { if typing { model.detent = .large } }
    }

    var quick: some View {
        HStack(spacing: 8) {
            if let h = model.home {
                chip("Home", "house.fill") { model.directions(to: h) }
            } else {
                chip("Set home", "house") { model.picking = .home; typing = true }
            }
            chip("Food", "fork.knife") { model.nearest("food", "Nearest food") }
            chip("Toilets", "toilet.fill") { model.nearest("toilets", "Nearest toilets") }
            chip("Status", "list.bullet") { model.panel = .status }
        }
        .listRowSeparator(.hidden)
    }

    var footer: some View {
        HStack {
            VStack(alignment: .leading) {
                Text(model.statusText)
                Text("\(pisteNames[model.skill]) runs and easier")
            }
            .font(.footnote).foregroundStyle(.secondary)
            Spacer()
            if model.refreshing { ProgressView() }
            else { Button { Task { await model.refresh() } } label: { Image(systemName: "arrow.clockwise") }.accessibilityLabel("Refresh status") }
            Button { model.panel = .settings } label: { Image(systemName: "gearshape.fill") }.accessibilityLabel("Settings")
        }
        .buttonStyle(.borderless).imageScale(.large)
    }

    func chip(_ text: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) { Image(systemName: icon).font(.title3).frame(height: 24); Text(text).font(.footnote).lineLimit(1) }
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered).buttonBorderShape(.roundedRectangle(radius: 14))
    }

    func row(_ p: Place, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { PlaceRow(model: model, place: p) }.foregroundStyle(.primary)
    }
}

struct PlaceRow: View {
    @ObservedObject var model: Model
    let place: Place
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: place.icon).frame(width: 28)
            VStack(alignment: .leading) {
                Text(place.name)
                Text(model.router.area(place.node) == "3v" ? "3 Vallées" : "Paradiski").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let o = place.osm, model.closedNow.contains(o) { Text("Closed").font(.caption.bold()).foregroundStyle(.red) }
        }
        .contentShape(Rectangle())
    }
}

struct PlaceCard: View {
    @ObservedObject var model: Model
    let place: Place

    var body: some View {
        let condition = place.osm.flatMap { model.live[$0] }
        let edge = model.router.r.edges.first { $0.osm == place.osm && place.osm != nil }
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(place.name).font(.title2.bold())
                        HStack(spacing: 6) {
                            if let d = edge?.diff, edge?.kind == "piste" {
                                Circle().fill(pisteColors[min(d, 3)]).frame(width: 12, height: 12)
                                Text("\(pisteNames[min(d, 3)]) piste")
                            } else {
                                Text(place.kind.capitalized)
                            }
                        }
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { model.selected = nil; model.detent = .height(sheetPeek) } label: { Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.secondary) }
                        .accessibilityLabel("Close")
                }
                if let o = place.osm {
                    let shut = model.closedNow.contains(o)
                    Label(shut ? "Closed" : condition == nil ? "No live status" : "Open", systemImage: shut ? "xmark.octagon.fill" : condition == nil ? "questionmark.circle" : "checkmark.circle.fill")
                        .foregroundStyle(shut ? .red : condition == nil ? .secondary : .green).font(.headline)
                    if let h = model.rules.hours["\(o)"] { Label("\(h[0]) to \(h[1])", systemImage: "clock") }
                    if let w = condition?.wait { Label("\(w) min queue", systemImage: "person.3.fill") }
                    if condition?.groomed == true { Label("Groomed", systemImage: "snowflake") }
                    if let n = condition?.note { Label(n.capitalized, systemImage: "info.circle") }
                    Picker("Status", selection: Binding(
                        get: { model.overrides["\(o)"].map { $0 ? 2 : 1 } ?? 0 },
                        set: { model.overrides["\(o)"] = $0 == 0 ? nil : $0 == 2 })) {
                        Text("Live").tag(0); Text("It's open").tag(1); Text("It's closed").tag(2)
                    }
                    .pickerStyle(.segmented)
                }
                Button { model.directions(to: place) } label: { Label("Directions", systemImage: "arrow.triangle.turn.up.right.diamond.fill").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                HStack {
                    Button("Start from here") { model.from = place; model.selected = nil; model.picking = .destination }
                    Button("Set as home") { model.home = place }
                    if model.testMode { Button("I'm here") { model.moveTest([place.lat, place.lon]); model.selected = nil } }
                }
                .buttonStyle(.bordered)
            }
            .padding()
        }
    }
}

struct StepRow: View {
    let step: Step
    var body: some View {
        HStack(spacing: 12) {
            if step.kind == "piste" {
                Image(systemName: "figure.skiing.downhill").foregroundStyle(.white).frame(width: 34, height: 34)
                    .background(pisteColors[min(step.diff ?? 2, 3)], in: Circle())
                    .accessibilityLabel("\(pisteNames[min(step.diff ?? 2, 3)]) piste")
            } else {
                Image(systemName: step.kind == "lift" ? "cablecar.fill" : "figure.walk").foregroundStyle(.white).frame(width: 34, height: 34)
                    .background(step.kind == "lift" ? Color.purple : Color.gray, in: Circle())
            }
            Text(step.title)
            Spacer()
            Text("\(step.minutes) min").foregroundStyle(.secondary).monospacedDigit()
        }
    }
}

struct ChoiceCard: View {
    let choice: Choice
    let selected: Bool

    var body: some View {
        let shares = choice.piste.map { choice.skied > 0 ? $0 / choice.skied : 0 }
        let split = shares.enumerated().filter { $0.element >= 0.005 }
        VStack(alignment: .leading, spacing: 4) {
            Text(choice.label).font(.subheadline.bold())
            Text("\(max(1, Int(choice.total / 60))) min · \(String(format: "%.1f", choice.metres / 1000)) km").monospacedDigit()
            Text("\(choice.lifts) \(choice.lifts == 1 ? "lift" : "lifts") · \(String(format: "%.1f", choice.skied / 1000)) km skiing").font(.caption).foregroundStyle(.secondary)
            GeometryReader { g in
                HStack(spacing: 0) {
                    ForEach(split, id: \.offset) { pisteColors[$0.offset].frame(width: g.size.width * $0.element) }
                }
            }
            .frame(height: 8).clipShape(Capsule())
            Text(split.map { "\(pisteNames[$0.offset]) \(Int(($0.element * 100).rounded()))%" }.joined(separator: " · "))
                .font(.caption2).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true)
        }
        .padding(10)
        .frame(width: 190, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(selected ? Color.accentColor : .gray.opacity(0.3), lineWidth: selected ? 3 : 1))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct RouteCard: View {
    @ObservedObject var model: Model

    var body: some View {
        List {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(model.to?.name ?? "").font(.title3.bold())
                    Button {
                        model.picking = .start; model.detent = .large
                    } label: {
                        Label("From \(model.from?.name ?? "my location")", systemImage: "circle.circle")
                    }
                    if model.from != nil { Button("Use my location") { model.from = nil; model.replan(show: true) } }
                }
                Spacer()
                Button { model.clearRoute() } label: { Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.secondary) }
                    .accessibilityLabel("Close route")
            }
            .buttonStyle(.borderless)

            if let e = model.problem {
                Label(e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
            if let plan = model.plan {
                if model.plans.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(model.plans.enumerated()), id: \.offset) { i, p in
                                Button { model.choose(i) } label: { ChoiceCard(choice: p.choice, selected: i == model.picked) }
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .listRowSeparator(.hidden)
                } else {
                    ChoiceCard(choice: plan.choice, selected: true)
                }
                HStack {
                    VStack(alignment: .leading) {
                        Text("\(max(1, Int(plan.total / 60))) min").font(.title.bold()).monospacedDigit()
                        Text("Leave \(Clock.label(plan.startClock)), arrive \(Clock.label(plan.startClock + Int(plan.total / 60)))").font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if model.from == nil && !plan.edges.isEmpty {
                        Button { model.startNavigating() } label: {
                            HStack { Image(systemName: "location.north.fill"); Text("Go") }.font(.title3.bold()).padding(.horizontal)
                        }
                            .buttonStyle(.borderedProminent).controlSize(.large)
                    }
                }
                ForEach(plan.warnings, id: \.self) { Label($0, systemImage: "clock.badge.exclamationmark").foregroundStyle(.orange) }
                if plan.steps.isEmpty { Text("You're already there.") }
                ForEach(plan.steps) { StepRow(step: $0) }
            }
        }
        .listStyle(.plain)
        .padding(.top, 8)
    }
}

struct NavigationCard: View {
    @ObservedObject var model: Model

    var body: some View {
        let steps = model.plan?.steps ?? []
        List {
            VStack(alignment: .leading, spacing: 10) {
                if model.arrived {
                    Label("You've arrived", systemImage: "flag.checkered").font(.title2.bold())
                } else if model.stepIndex < steps.count {
                    StepRow(step: steps[model.stepIndex]).font(.title3.bold())
                }
                HStack {
                    if !model.arrived { Text("\(model.minutesLeft) min left").monospacedDigit().foregroundStyle(.secondary) }
                    Spacer()
                    if model.testMode { Button(model.autoSkiing ? "Pause" : "Auto-ski") { model.toggleAutoSki() }.buttonStyle(.bordered) }
                    Button(model.arrived ? "Done" : "End") { if model.arrived { model.clearRoute() } else { model.stopNavigating() } }
                        .buttonStyle(.borderedProminent).tint(model.arrived ? .blue : .red)
                }
                .controlSize(.large)
            }
            if !model.arrived && model.stepIndex + 1 < steps.count {
                Section("Then") { ForEach(steps[(model.stepIndex + 1)...]) { StepRow(step: $0) } }
            }
        }
        .listStyle(.plain)
        .padding(.top, 8)
    }
}
