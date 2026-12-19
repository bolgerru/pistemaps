import SwiftUI
import MapKit
import CoreLocation
import Combine

final class Loc: NSObject, CLLocationManagerDelegate, ObservableObject {
    let m = CLLocationManager()
    @Published var last: CLLocation?
    override init() {
        super.init()
        m.delegate = self
        m.desiredAccuracy = kCLLocationAccuracyBest
        m.requestWhenInUseAuthorization()
        m.startUpdatingLocation()
    }
    func locationManager(_ m: CLLocationManager, didUpdateLocations l: [CLLocation]) { last = l.last }
}

func coord(_ p: [Double]) -> CLLocationCoordinate2D { .init(latitude: p[0], longitude: p[1]) }
let pisteColors: [Color] = [.green, .blue, .red, .black]
let pisteNames = ["Green", "Blue", "Red", "Black"]

struct Place: Identifiable, Codable, Hashable {
    var name: String
    var kind: String // lift, piste, restaurant, bar, cafe, toilets, station, pin
    var lat: Double, lon: Double
    var node: Int
    var osm: Int?
    var id: String { "\(kind)|\(name)|\(lat)|\(lon)" }
    var icon: String {
        switch kind {
        case "lift", "station": return "cablecar.fill"
        case "piste": return "figure.skiing.downhill"
        case "restaurant": return "fork.knife"
        case "bar", "cafe": return "cup.and.saucer.fill"
        case "toilets": return "toilet.fill"
        default: return "mappin"
        }
    }
}

struct MapLine: Identifiable {
    let id: Int, osm: Int
    let coords: [CLLocationCoordinate2D]
    let color: Color
    let lift: Bool
    let minLat: Double, maxLat: Double, minLon: Double, maxLon: Double
}

struct Plan {
    var choice: Choice
    var total: Double { choice.total }
    var edges: [Edge] { choice.edges }
    var steps: [Step] { choice.steps }
    var path: [[CLLocationCoordinate2D]]
    var warnings: [String]
    var startClock: Int
}

let sheetPeek: CGFloat = 230
enum Panel: String, Identifiable { case status, settings, sos; var id: String { rawValue } }
enum Picking { case destination, start, home, testLocation }

@MainActor final class Model: ObservableObject {
    let router: Router
    let rules: StatusRules
    let places: [Place]
    let lines: [MapLine]
    let loc = Loc()
    private let d = UserDefaults.standard
    private var bag = Set<AnyCancellable>()

    // settings
    @Published var skill: Int { didSet { d.set(skill, forKey: "skill"); replan() } }
    @Published var pass: String { didSet { d.set(pass, forKey: "pass"); replan() } }
    @Published var overrides: [String: Bool] { didSet { d.set(overrides, forKey: "overrides"); replan() } } // true = closed
    @Published var home: Place? { didSet { save(home, "home") } }
    @Published var recents: [Place] { didSet { save(recents, "recents") } }

    // live status
    @Published var live: [Int: Condition] = [:]
    @Published var updated: Date?
    @Published var refreshing = false
    @Published var statusProblem: String?

    // test mode: fake position and time of day, for trying the app away from the mountain
    @Published var testMode = false { didSet { if !testMode { stopAutoSki() }; replan() } }
    @Published var testClock = 10 * 60 { didSet { replan() } }
    @Published var pretendClosures = false { didSet { replan() } }
    @Published var testPosition: [Double]?
    private var autoSki: Task<Void, Never>?
    @Published var autoSkiing = false

    // screen state
    @Published var panel: Panel?
    @Published var picking = Picking.destination
    @Published var query = ""
    @Published var selected: Place?
    @Published var from: Place? // nil = my location
    @Published var to: Place?
    @Published var targets: [Int] = [] // more than one for "nearest toilet"
    @Published var plans: [Plan] = []
    @Published var picked = 0
    var plan: Plan? { plans.indices.contains(picked) ? plans[picked] : nil }
    @Published var problem: String?
    @Published var navigating = false
    @Published var stepIndex = 0
    @Published var arrived = false
    @Published var detent = PresentationDetent.height(sheetPeek)
    @Published var region = MKCoordinateRegion(center: .init(latitude: 45.505, longitude: 6.69), span: .init(latitudeDelta: 0.09, longitudeDelta: 0.09))
    @Published var camera: MapCameraPosition = .region(MKCoordinateRegion(center: .init(latitude: 45.505, longitude: 6.69), span: .init(latitudeDelta: 0.09, longitudeDelta: 0.09)))
    private var follower = Follower(lines: [])
    private var offCount = 0

    init() {
        func load<T: Decodable>(_ name: String) -> T {
            try! JSONDecoder().decode(T.self, from: Data(contentsOf: Bundle.module.url(forResource: name, withExtension: "json")!))
        }
        let r: Resort = load("resort")
        let rt = Router(r)
        router = rt
        rules = load("status")

        var ps = r.pois.map { Place(name: $0.name, kind: $0.type, lat: $0.lat, lon: $0.lon, node: $0.node) }
        var seen = Set<String>()
        for e in r.edges where (e.kind == "lift" || e.kind == "piste") && !e.name.isEmpty && seen.insert("\(e.kind)\(e.name)\(e.area)").inserted {
            ps.append(Place(name: e.name, kind: e.kind, lat: r.nodes[e.from][0], lon: r.nodes[e.from][1], node: e.from, osm: e.osm))
        }
        places = ps
        lines = Model.mapLines(r)

        skill = UserDefaults.standard.object(forKey: "skill") as? Int ?? 2
        pass = UserDefaults.standard.string(forKey: "pass") ?? "both"
        overrides = UserDefaults.standard.dictionary(forKey: "overrides") as? [String: Bool] ?? [:]
        func saved<T: Decodable>(_ key: String) -> T? {
            UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
        }
        // Node numbers change when the map data is rebuilt, so saved places are re-snapped by position.
        func snap(_ p: Place) -> Place {
            var q = p
            q.node = rt.nearest(lat: p.lat, lon: p.lon, n: 1, maxM: 2000).first?.0 ?? 0
            return q
        }
        home = (saved("home") as Place?).map(snap)
        recents = (saved("recents") as [Place]? ?? []).map(snap)

        applyFeeds()
        loc.$last.sink { [weak self] _ in DispatchQueue.main.async { self?.moved() } }.store(in: &bag)
    }

    // One polyline per stretch of way: far fewer map overlays than one per graph edge.
    static func mapLines(_ r: Resort) -> [MapLine] {
        var out: [MapLine] = [], drawn = Set<String>(), run: [[Double]] = [], last: Edge?
        func flush() {
            guard let e = last, run.count > 1 else { return }
            let la = run.map { $0[0] }, lo = run.map { $0[1] }
            out.append(MapLine(id: out.count, osm: e.osm, coords: run.map(coord), color: e.kind == "lift" ? .purple : pisteColors[min(e.diff ?? 2, 3)],
                               lift: e.kind == "lift", minLat: la.min()!, maxLat: la.max()!, minLon: lo.min()!, maxLon: lo.max()!))
        }
        for e in r.edges where e.kind != "walk" {
            guard let c = e.coords, c.count > 1, drawn.insert("\(e.osm)-\(min(e.from, e.to))-\(max(e.from, e.to))").inserted else { continue }
            if let l = last, l.osm == e.osm, l.to == e.from { run += c.dropFirst() } else { flush(); run = c }
            last = e
        }
        flush()
        return out
    }

    var visibleLines: [MapLine] {
        let la = region.span.latitudeDelta * 0.8, lo = region.span.longitudeDelta * 0.8, c = region.center
        return lines.filter { $0.maxLat > c.latitude - la && $0.minLat < c.latitude + la && $0.maxLon > c.longitude - lo && $0.minLon < c.longitude + lo }
    }

    private func save<T: Encodable>(_ v: T, _ key: String) { d.set(try? JSONEncoder().encode(v), forKey: key) }

    // MARK: position and time

    var position: [Double]? {
        if testMode { return testPosition }
        return loc.last.map { [$0.coordinate.latitude, $0.coordinate.longitude] }
    }
    var clockNow: Int { testMode ? testClock : Clock.minutes(Date()) }
    // Outside lift hours a plan is for the next morning.
    var planClock: Int { clockNow >= 9 * 60 && clockNow < 17 * 60 ? clockNow : 9 * 60 + 30 }

    // MARK: status

    // Precedence: your manual setting > (test) pretend closures > live feed > open.
    var closedNow: Set<Int> {
        var s = Set(live.filter { $0.value.closed }.keys)
        if testMode && pretendClosures { s.formUnion(router.r.edges.filter { $0.kind == "lift" && $0.osm % 7 == 0 }.map(\.osm)) }
        for (k, v) in overrides { if let o = Int(k) { if v { s.insert(o) } else { s.remove(o) } } }
        return s
    }

    private var feedFiles: [(file: String, url: String)] {
        [("lumiplay.json", rules.lumiplay.url), ("lifts.json", rules.itinemap.base + "/get-lifts"), ("tracks.json", rules.itinemap.base + "/get-tracks")]
    }
    private func cacheURL(_ file: String) -> URL { URL.cachesDirectory.appending(path: file) }

    private func cached<T: Decodable>(_ file: String, _ type: T.Type) -> (T, Date)? {
        let url = cacheURL(file)
        guard let data = try? Data(contentsOf: url), let v = try? JSONDecoder().decode(T.self, from: data),
              let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return nil }
        return (v, date)
    }

    // Saved feeds older than a day are not used: better "unknown, assume open" than yesterday's closures.
    private func applyFeeds() {
        func fresh(_ d: Date) -> Bool { Date().timeIntervalSince(d) < 24 * 3600 }
        let lp = cached("lumiplay.json", LumiplayFeed.self).flatMap { fresh($0.1) ? Snapshot(items: $0.0.items, fetched: $0.1) : nil }
        let li = cached("lifts.json", [ItinemapItem].self).flatMap { fresh($0.1) ? Snapshot(items: $0.0, fetched: $0.1) : nil }
        let tr = cached("tracks.json", [ItinemapItem].self).flatMap { fresh($0.1) ? Snapshot(items: $0.0, fetched: $0.1) : nil }
        live = conditions(rules, lumiplay: lp, lifts: li, tracks: tr)
        updated = [lp?.fetched, li?.fetched, tr?.fetched].compactMap { $0 }.min()
    }

    func refresh() async {
        if refreshing { return }
        refreshing = true
        defer { refreshing = false }
        var failed = 0
        for f in feedFiles {
            do {
                var req = URLRequest(url: URL(string: f.url)!)
                req.timeoutInterval = 15
                req.cachePolicy = .reloadIgnoringLocalCacheData
                let (data, res) = try await URLSession.shared.data(for: req)
                guard (res as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                try data.write(to: cacheURL(f.file), options: .atomic)
            } catch { failed += 1 }
        }
        statusProblem = failed == 0 ? nil : failed == feedFiles.count ? "No connection" : "Some resorts did not update"
        applyFeeds()
        if !navigating { replan() }
    }

    var statusText: String {
        let age = updated.map { "Live status \($0.formatted(date: .omitted, time: .shortened))" } ?? "No live status, assuming open"
        return [age, statusProblem].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: searching and choosing

    var results: [Place] {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.count < 2 { return [] }
        let hits = places.filter { $0.name.localizedStandardContains(q) }
        // names that start with the query first, then lifts before pistes before the rest
        let rank = { (p: Place) in (p.name.lowercased().hasPrefix(q.lowercased()) ? 0 : 10) + (["lift": 0, "station": 1, "piste": 2][p.kind] ?? 3) }
        var seen = Set<String>()
        return Array(hits.sorted { (rank($0), $0.name) < (rank($1), $1.name) }.filter { seen.insert("\($0.kind == "station" ? "lift" : $0.kind)\($0.name.lowercased().filter { $0.isLetter || $0.isNumber })\(router.area($0.node))").inserted }.prefix(30))
    }

    func focus(_ lat: Double, _ lon: Double, _ span: Double = 0.012) {
        camera = .region(MKCoordinateRegion(center: .init(latitude: lat, longitude: lon), span: .init(latitudeDelta: span, longitudeDelta: span)))
    }

    func pick(_ p: Place) {
        query = ""
        switch picking {
        case .destination:
            selected = p
            plans = []; problem = nil; to = nil
            focus(p.lat, p.lon)
            detent = .medium
        case .start:
            from = p; picking = .destination; replan()
        case .home:
            home = p; picking = .destination
        case .testLocation:
            moveTest([p.lat, p.lon]); picking = .destination; focus(p.lat, p.lon)
        }
    }

    // A tap on the map picks the nearest lift or piste, otherwise drops a pin.
    func tapped(_ c: CLLocationCoordinate2D) {
        if navigating { if testMode { moveTest([c.latitude, c.longitude]) }; return }
        let p = [c.latitude, c.longitude]
        let reach = max(25, region.span.latitudeDelta * 111_000 * 0.015)
        var best: (Edge, Double)?
        for e in router.r.edges where e.kind != "walk" {
            guard let line = e.coords, let f = line.first, Router.dist(p, f) < 4000 else { continue }
            let dist = Follower.distance(p, line)
            if dist < reach && dist < (best?.1 ?? .infinity) { best = (e, dist) }
        }
        picking = .destination
        if let e = best?.0 {
            let node = e.from
            selected = Place(name: e.name.isEmpty ? (e.kind == "lift" ? "Lift" : "Piste") : e.name, kind: e.kind, lat: p[0], lon: p[1], node: node, osm: e.osm)
        } else if let n = router.nearest(lat: p[0], lon: p[1], n: 1).first?.0 {
            selected = Place(name: "Dropped pin", kind: "pin", lat: p[0], lon: p[1], node: n)
        } else {
            selected = nil
            return
        }
        plans = []; problem = nil; to = nil; query = ""
        detent = .medium
    }

    // MARK: routing

    func directions(to p: Place) {
        plans = []
        to = p; targets = [p.node]; selected = nil; picking = .destination
        recents = Array(([p] + recents.filter { $0.id != p.id }).prefix(6))
        replan(show: true)
    }

    // "Nearest toilets": route to whichever one is quickest to reach.
    func nearest(_ kind: String, _ label: String) {
        let kinds = kind == "food" ? ["restaurant", "bar", "cafe"] : [kind]
        let found = places.filter { kinds.contains($0.kind) }
        to = Place(name: label, kind: kinds[0], lat: 0, lon: 0, node: -1)
        targets = found.map(\.node); selected = nil; plans = []
        replan(show: true)
    }

    func clearRoute() {
        stopNavigating()
        to = nil; from = nil; plans = []; problem = nil; selected = nil; targets = []
        detent = .height(sheetPeek)
    }

    func replan(show: Bool = false) {
        guard let dest = to else { return }
        let wanted = plan?.choice.label // a re-plan keeps the kind of route you chose
        plans = []; problem = nil
        let starts: [(Int, Double)]
        if let f = from { starts = [(f.node, 0)] }
        else if let p = position { starts = router.starts(lat: p[0], lon: p[1]) }
        else { problem = testMode ? "Set your test location first." : "Waiting for GPS. Or choose a start point."; detent = .medium; return }
        let options = Options(skill: skill, pass: pass, closed: closedNow)
        let found = router.choices(starts: starts, targets: targets, options)
        if found.isEmpty {
            if case .fail(let m) = router.route(starts: starts, targets: targets, options) { problem = m }
        } else {
            // "Nearest ..." results get the real name of the place reached.
            if dest.node == -1, let end = found[0].edges.last?.to ?? starts.first?.0,
               let hit = places.first(where: { $0.node == end && targets.contains($0.node) && ($0.kind == dest.kind || dest.kind == "restaurant") }) {
                to = hit; targets = [hit.node]
            }
            plans = found.map { c in
                Plan(choice: c, path: c.edges.map { router.line($0).map(coord) },
                     warnings: router.lateLifts(c.edges, clock: planClock, hours: rules.hours), startClock: planClock)
            }
            picked = found.firstIndex { $0.label == wanted } ?? 0
        }
        if show {
            detent = .medium
            frameRoute()
        }
    }

    private func frameRoute() {
            if let all = plan?.path.flatMap({ $0 }), let first = all.first {
                let rect = all.reduce(MKMapRect(origin: MKMapPoint(first), size: .init())) { $0.union(MKMapRect(origin: MKMapPoint($1), size: .init())) }
                // The sheet covers the lower half, so frame the route in the part of the map above it.
                let aspect = 2.17 // screen height / width on current iPhones
                let width = max(rect.width / 0.7, rect.height / (0.3 * aspect), 600 * MKMapPointsPerMeterAtLatitude(first.latitude))
                camera = .rect(MKMapRect(x: rect.midX - width / 2, y: rect.midY - 0.29 * width * aspect, width: width, height: width * aspect))
            }
    }

    // MARK: navigating

    func choose(_ i: Int) {
        picked = i
        frameRoute()
    }

    func startNavigating() {
        guard let p = plan, !p.edges.isEmpty else { return }
        from = nil
        follower = Follower(lines: p.edges.map { router.line($0) })
        stepIndex = 0; arrived = false; offCount = 0; navigating = true
        detent = .height(sheetPeek)
        UIApplication.shared.isIdleTimerDisabled = true
        if testMode && testPosition == nil { testPosition = follower.lines.first?.first }
        if let here = position { focus(here[0], here[1], 0.008) }
    }

    func stopNavigating() {
        navigating = false; arrived = false
        stopAutoSki()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func moveTest(_ p: [Double]) { testPosition = p; moved() }

    private func moved() {
        guard navigating, let p = position, let route = plan else { return }
        if follower.update(p) {
            offCount = 0
            stepIndex = route.steps.firstIndex { $0.last >= follower.index } ?? max(0, route.steps.count - 1)
            if follower.arrived(p) { arrived = true; stopAutoSki() }
            focus(p[0], p[1], 0.008)
        } else {
            offCount += 1
            if offCount >= 3 || testMode { // a single bad GPS fix should not re-route
                offCount = 0
                from = nil
                replan()
                if let new = plan { follower = Follower(lines: new.edges.map { router.line($0) }); stepIndex = 0 }
                else { stopNavigating() }
            }
        }
    }

    var minutesLeft: Int {
        guard let p = plan else { return 0 }
        return p.edges.dropFirst(follower.index).reduce(0) { $0 + $1.secs + ($1.wait ?? 0) } / 60
    }

    // Test mode: move the fake position along the route.
    func toggleAutoSki() {
        if autoSkiing { stopAutoSki(); return }
        autoSkiing = true
        let points = follower.lines.dropFirst(follower.index).flatMap { line in
            zip(line, line.dropFirst()).flatMap { a, b -> [[Double]] in
                let n = max(1, Int(Router.dist(a, b) / 40))
                return (1...n).map { [a[0] + (b[0] - a[0]) * Double($0) / Double(n), a[1] + (b[1] - a[1]) * Double($0) / Double(n)] }
            }
        }
        autoSki = Task {
            for p in points {
                try? await Task.sleep(for: .milliseconds(300))
                if Task.isCancelled { return }
                moveTest(p)
            }
            stopAutoSki()
        }
    }
    func stopAutoSki() { autoSki?.cancel(); autoSki = nil; autoSkiing = false }
}
