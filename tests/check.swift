// Off-device checks of the Foundation-only code. Run with tests/swift.sh (Linux/WSL).
import Foundation

struct Case: Decodable { let from: Int, to: Int, skill: Int; let total: Double? }
func read<T: Decodable>(_ path: String) -> T { try! JSONDecoder().decode(T.self, from: Data(contentsOf: URL(fileURLWithPath: path))) }
func check(_ ok: Bool, _ what: String) { if !ok { print("FAIL: \(what)"); exit(1) } }

@main struct Check {
    static func main() {
        let resort: Resort = read("Sources/PisteMaps/Resources/resort.json")
        let router = Router(resort)
        let cases: [Case] = read("tests/cases.json")
        for c in cases {
            var total: Double?
            if case .ok(let t, _, _) = router.route(starts: [(c.from, 0)], targets: [c.to], Options(skill: c.skill, pass: "both", closed: [])) { total = t }
            check(total == c.total, "route \(c.from)->\(c.to) skill \(c.skill): swift \(String(describing: total)) node \(String(describing: c.total))")
        }
        print("router matches route.mjs on \(cases.count) cases")

        // status rules: end-of-day "closed" must not block planning, real closures must
        let rules: StatusRules = read("Sources/PisteMaps/Resources/status.json")
        let daytime = { (ids: [Int]) in (rules.hours["\(ids[0])"]?[1] ?? "16:30") < "20:00" } // a few run into the night
        let (lpId, osm) = rules.lumiplay.rules.first { daytime($0.value) }!
        func at(_ h: Int) -> Date { Clock.paris.date(from: DateComponents(year: 2027, month: 1, day: 12, hour: h))! }
        func lp(_ status: String, _ msg: String?, _ hour: Int) -> Bool {
            let message = msg.map { "{\"content\":\"\($0)\"}" } ?? "null"
            let json = "{\"items\":[{\"id\":\(lpId),\"openingStatus\":\"\(status)\",\"message\":\(message)}]}"
            let feed = try! JSONDecoder().decode(LumiplayFeed.self, from: Data(json.utf8))
            return conditions(rules, lumiplay: Snapshot(items: feed.items, fetched: at(hour)), lifts: nil, tracks: nil)[osm[0]]!.closed
        }
        check(lp("CLOSED", nil, 11), "closed during the day")
        check(!lp("OPEN", nil, 11), "open during the day")
        check(!lp("CLOSED", nil, 22), "plain closed in the evening is end of day")
        check(!lp("CLOSED", "CLOSED FOR THE DAY", 22), "closed for the day")
        check(lp("CLOSED", "THIN SNOW LAYER", 22), "snow closure persists")
        check(!lp("FORECAST", nil, 22), "forecast in the evening")
        let (imId, imOsm) = rules.itinemap.lifts.first { daytime($0.value) }!
        func im(_ opened: Bool, _ planned: Bool, _ hour: Int) -> Bool {
            let items = try! JSONDecoder().decode([ItinemapItem].self, from: Data("[{\"id\":\(imId),\"opened\":\(opened),\"openedScheduled\":\(planned)}]".utf8))
            return conditions(rules, lumiplay: nil, lifts: Snapshot(items: items, fetched: at(hour)), tracks: nil)[imOsm[0]]!.closed
        }
        check(im(false, true, 11), "3V shut during the day")
        check(!im(false, true, 22), "3V scheduled lift in the evening")
        check(im(false, false, 22), "3V not scheduled")
        print("status rules ok")

        // following a route: stays on it, notices leaving it, notices arrival
        guard case .ok(_, let edges, let steps) = router.route(starts: [(cases.first { ($0.total ?? 0) > 1200 }!.from, 0)], targets: [cases.first { ($0.total ?? 0) > 1200 }!.to], Options(skill: 3, pass: "both", closed: [])) else { check(false, "no sample route"); return }
        var f = Follower(lines: edges.map { router.line($0) })
        check(!steps.isEmpty && steps.last!.last < edges.count, "steps index the route")
        for line in f.lines { for p in line { check(f.update(p), "on-route point reported off route") } }
        check(f.arrived(f.lines.last!.last!), "arrival")
        check(!f.update([45.0, 6.0]), "far away is off route")
        // standing part way down a piste starts downhill from there
        let piste = resort.edges.first { $0.kind == "piste" && ($0.coords?.count ?? 0) > 3 && $0.secs > 30 }!
        let mid = piste.coords![piste.coords!.count / 2]
        check(router.starts(lat: mid[0], lon: mid[1]).contains { $0.0 == piste.to }, "start on piste")
        check(!router.lateLifts(edges, clock: 16 * 60 + 25, hours: rules.hours).isEmpty || !edges.contains { $0.kind == "lift" }, "last lift warning")
        // standing at a lift base where a piste also starts must still allow taking the lift
        func poi(_ n: String) -> Poi { resort.pois.first { $0.name == n }! }
        let a = poi("Plagne 1800"), b = poi("Belle Plagne"), o = Options(skill: 2, pass: "both", closed: [])
        let gps = resort.nodes[a.node]
        if case .fail(let m) = router.route(starts: router.starts(lat: gps[0], lon: gps[1]), targets: [b.node], o) { check(false, "from the Plagne 1800 GPS position: \(m)") }
        let ch = router.choices(starts: router.starts(lat: gps[0], lon: gps[1]), targets: [b.node], o)
        check(ch.count > 1, "more than one route choice")
        check(Set(ch.map { $0.edges.map(\.id) }).count == ch.count, "choices differ")
        for c in ch {
            check(c.edges.allSatisfy { $0.kind != "piste" || ($0.diff ?? 2) <= o.skill }, "choice stays within level")
            check(c.skied > 0 && c.skied <= c.metres && c.lifts > 0, "choice numbers")
            print("  \(c.label): \(Int(c.total / 60)) min, \(Int(c.metres)) m, \(c.lifts) lifts, piste \(c.piste.map { Int($0) })")
        }
        print("following ok")
    }
}
