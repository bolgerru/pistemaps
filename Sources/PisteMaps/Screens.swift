import SwiftUI

// Full-screen panels: what's open, settings, emergency.

struct StatusList: View {
    @ObservedObject var model: Model
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var kind = "lift"
    @State private var area = "3v"

    var body: some View {
        let closed = model.closedNow
        var seen = Set<String>()
        // one row per name: several OSM ways can make up one lift or piste
        var groups: [String: [Int]] = [:]
        for e in model.router.r.edges where e.kind == kind && e.area == area && !e.name.isEmpty && seen.insert("\(e.name)|\(e.osm)").inserted {
            groups[e.name, default: []].append(e.osm)
        }
        let names = groups.keys.filter { query.isEmpty || $0.localizedStandardContains(query) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let open = groups.values.filter { $0.allSatisfy { !closed.contains($0) } }.count
        return NavigationStack {
            List {
                Picker("Area", selection: $area) { Text("3 Vallées").tag("3v"); Text("Paradiski").tag("paradiski") }.pickerStyle(.segmented)
                Picker("Type", selection: $kind) { Text("Lifts").tag("lift"); Text("Pistes").tag("piste") }.pickerStyle(.segmented)
                Section("\(open) of \(groups.count) open · \(model.statusText)") {
                    ForEach(names, id: \.self) { name in
                        let ids = groups[name]!
                        let shut = ids.filter { closed.contains($0) }.count
                        let known = ids.contains { model.live[$0] != nil }
                        HStack {
                            Text(name)
                            Spacer()
                            Text(shut == ids.count ? "Closed" : shut > 0 ? "Part open" : known ? "Open" : "No data")
                                .foregroundStyle(shut == ids.count ? .red : shut > 0 ? .orange : known ? .green : .secondary)
                        }
                    }
                }
            }
            .searchable(text: $query)
            .navigationTitle("Open and closed")
            .toolbar { Button("Done") { dismiss() } }
            .refreshable { await model.refresh() }
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: Model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Skiing") {
                    Picker("Hardest runs", selection: $model.skill) { Text("Blue (beginner)").tag(1); Text("Red (intermediate)").tag(2); Text("Black (advanced)").tag(3) }
                    Picker("Lift pass", selection: $model.pass) { Text("Paradiski").tag("paradiski"); Text("3 Vallées").tag("3v"); Text("Both").tag("both") }
                }
                Section("Home") {
                    Text(model.home?.name ?? "Not set").foregroundStyle(model.home == nil ? .secondary : .primary)
                    Button("Choose where you're staying") { model.picking = .home; model.selected = nil; model.detent = .large; dismiss() }
                }
                Section {
                    Toggle("Test mode", isOn: $model.testMode)
                    if model.testMode {
                        Stepper("Time on the mountain: \(Clock.label(model.testClock))", value: $model.testClock, in: 8 * 60...18 * 60, step: 30)
                        Toggle("Pretend some lifts are closed", isOn: $model.pretendClosures)
                        Button("Choose my pretend location") { model.picking = .testLocation; model.selected = nil; model.detent = .large; dismiss() }
                    }
                } header: {
                    Text("Try it from home")
                } footer: {
                    Text("Uses a pretend location and time. While navigating you can tap the map to move, or press Auto-ski. Live status stays real.")
                }
                if !model.overrides.isEmpty {
                    Section { Button("Clear my open/closed changes (\(model.overrides.count))", role: .destructive) { model.overrides = [:] } }
                }
                Section("About") {
                    Text("Map data © OpenStreetMap contributors (ODbL). Live status from the resorts' public feeds. Always follow piste signs and patrollers over this app.")
                        .font(.footnote)
                }
            }
            .navigationTitle("Settings")
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}

struct EmergencyView: View {
    @ObservedObject var model: Model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let here = model.position
        let posts = here.map { p in
            model.rules.patrol.map { ($0, Router.dist(p, [$0.lat, $0.lon])) }.filter { $0.1 < 15_000 }.sorted { $0.1 < $1.1 }.prefix(3).map { $0 }
        } ?? []
        NavigationStack {
            List {
                Section {
                    call("Call 112", "112")
                } footer: {
                    Text("European emergency number.")
                }
                Section("Ski patrol") {
                    ForEach(posts, id: \.0.name) { post, metres in
                        call("\(post.name) · \(Int(metres)) m", post.phone)
                    }
                    if posts.isEmpty { Text("No patrol number for this area in the app. Call 112, or use the number on your piste map or at a lift station.") }
                }
                Section("Tell them where you are") {
                    if let p = here {
                        Text(String(format: "%.5f, %.5f", p[0], p[1])).font(.title3.monospacedDigit()).textSelection(.enabled)
                        if let near = nearby(p) { Text(near) }
                    } else {
                        Text("No GPS fix yet.")
                    }
                }
            }
            .navigationTitle("Emergency")
            .toolbar { Button("Done") { dismiss() } }
        }
    }

    func call(_ label: String, _ number: String) -> some View {
        Link(destination: URL(string: "tel://\(number.filter(\.isNumber))")!) {
            Label("\(label)  (\(number))", systemImage: "phone.fill").font(.headline).padding(.vertical, 6)
        }
    }

    func nearby(_ p: [Double]) -> String? {
        let named = model.router.r.edges.filter { $0.kind != "walk" && !$0.name.isEmpty && $0.coords != nil && Router.dist(p, $0.coords![0]) < 3000 }
        guard let best = named.map({ ($0, Follower.distance(p, $0.coords!)) }).min(by: { $0.1 < $1.1 }), best.1 < 500 else { return nil }
        return "Near \(best.0.name) (\(best.0.kind)), \(Int(best.1)) m"
    }
}
