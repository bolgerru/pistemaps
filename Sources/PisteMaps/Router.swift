import Foundation

// Model: mirrors resort.json (written by data/build.mjs).
struct Edge: Decodable {
    let id: Int, osm: Int, from: Int, to: Int, secs: Int
    let kind: String, name: String, area: String
    let diff: Int?, lift: String?, wait: Int?
    let coords: [[Double]]?
}
struct Poi: Decodable { let name: String, type: String; let lat: Double, lon: Double; let node: Int }
struct Resort: Decodable { let nodes: [[Double]]; let edges: [Edge]; let pois: [Poi] }

struct Options { var skill: Int; var pass: String; var closed: Set<Int> } // skill = max piste level 1/2/3; pass = paradiski|3v|both
struct Step: Identifiable {
    let id = UUID()
    let kind: String, name: String
    let diff: Int?
    var secs: Int
    var first: Int, last: Int // edge indices into the route
    var title: String {
        switch kind {
        case "lift": return "Take \(name.isEmpty ? "the lift" : name)"
        case "piste": return "Ski \(name.isEmpty ? "the link piste" : name)"
        default: return "Walk"
        }
    }
    var minutes: Int { max(1, Int((Double(secs) / 60).rounded())) }
}
enum RouteResult { case ok(total: Double, edges: [Edge], steps: [Step]); case fail(String) }

// One way of getting there, with the numbers used to compare it.
struct Choice {
    var label: String
    let total: Double // seconds
    let edges: [Edge]
    let steps: [Step]
    let metres: Double
    let lifts: Int
    let piste: [Double] // metres skied on green, blue, red, black
    var skied: Double { piste.reduce(0, +) }
    var hard: Double { piste[2] + piste[3] }
}

// Port of data/route.mjs: keep the two in step.
final class Router {
    let r: Resort
    var adj: [[Edge]]
    static let gap = "Paradiski and 3 Vallées are not linked by lift. Allow about 1h30 by road (Moûtiers)."

    init(_ r: Resort) {
        self.r = r
        adj = Array(repeating: [], count: r.nodes.count)
        for e in r.edges { adj[e.from].append(e) }
    }

    static func dist(_ a: [Double], _ b: [Double]) -> Double {
        let m = 111320.0
        return hypot((a[0] - b[0]) * m, (a[1] - b[1]) * m * cos(a[0] * .pi / 180))
    }
    func area(_ n: Int) -> String { r.nodes[n][0] > 45.47 ? "paradiski" : "3v" }

    func nearest(lat: Double, lon: Double, n: Int = 3, maxM: Double = 400) -> [(Int, Double)] {
        r.nodes.enumerated().map { ($0.offset, Router.dist([lat, lon], $0.element)) }
            .filter { $0.1 <= maxM }.sorted { $0.1 < $1.1 }.prefix(n).map { ($0.0, $0.1 * 1.5) }
    }

    // Start points for a GPS position. Standing on a piste means carrying on downhill, not walking to the node above.
    func starts(lat: Double, lon: Double) -> [(Int, Double)] {
        let p = [lat, lon]
        var on: [(Int, Double)] = []
        for e in r.edges where e.kind == "piste" {
            guard let c = e.coords, let f = c.first, Router.dist(p, f) < 3000 else { continue }
            let d = Follower.distance(p, c)
            if d > 30 { continue }
            let total = Router.dist(c[0], p) + Router.dist(p, c[c.count - 1])
            let left = total > 0 ? Router.dist(p, c[c.count - 1]) / total : 0
            on.append((e.to, Double(e.secs) * left + d * 1.5))
        }
        return on.isEmpty ? nearest(lat: lat, lon: lon) : on
    }

    func line(_ e: Edge) -> [[Double]] { e.coords ?? [r.nodes[e.from], r.nodes[e.to]] }

    // Lifts on the route that would be shut by the time you reach them. `clock` = minutes after midnight at the start.
    func lateLifts(_ path: [Edge], clock: Int, hours: [String: [String]]) -> [String] {
        var t = 0, out: [String] = [], seen = Set<Int>()
        for e in path {
            if e.kind == "lift" && seen.insert(e.osm).inserted {
                let closes = Clock.minutes(hours["\(e.osm)"]?[1] ?? "16:30")
                let arrive = clock + t / 60
                if arrive >= closes - 10 {
                    let name = e.name.isEmpty ? "A lift" : e.name
                    out.append("\(name) closes \(Clock.label(closes)), you get there about \(Clock.label(arrive))")
                }
            }
            t += e.secs + (e.wait ?? 0)
        }
        return out
    }

    func allowed(_ e: Edge, _ o: Options, _ relax: Bool) -> Bool {
        if e.osm != 0 && o.closed.contains(e.osm) { return false }
        if e.kind == "piste" && !relax && (e.diff ?? 2) > o.skill { return false }
        if e.kind == "lift" && o.pass != "both" && e.area != o.pass { return false }
        return true
    }

    func run(_ starts: [(Int, Double)], _ targets: Set<Int>, _ o: Options, _ relax: Bool, _ cost: (Edge) -> Double = { Double($0.secs + ($0.wait ?? 0)) }) -> (Double, [Edge])? {
        var d = [Int: Double](), prev = [Int: Edge](), h = Heap()
        for s in starts where s.1 < (d[s.0] ?? .infinity) { d[s.0] = s.1; h.push((s.1, s.0)) }
        while !h.isEmpty {
            let (c, u) = h.pop()
            if c > d[u]! { continue }
            if targets.contains(u) {
                var path = [Edge](); var e = prev[u]
                while let ed = e { path.append(ed); e = prev[ed.from] }
                return (c, path.reversed())
            }
            for e in adj[u] where allowed(e, o, relax) {
                let nc = c + cost(e)
                if nc < (d[e.to] ?? .infinity) { d[e.to] = nc; prev[e.to] = e; h.push((nc, e.to)) }
            }
        }
        return nil
    }

    func route(starts: [(Int, Double)], targets: [Int], _ o: Options) -> RouteResult {
        if starts.isEmpty { return .fail("No piste or lift within 400 m of the start point.") }
        let t = Set(targets.filter { area($0) == area(starts[0].0) })
        if t.isEmpty { return .fail(Router.gap) }
        if let (c, p) = run(starts, t, o, false) { return .ok(total: c, edges: p, steps: steps(p)) }
        if let (_, p) = run(starts, t, o, true) {
            var seen = Set<String>()
            let hard = p.filter { $0.kind == "piste" && ($0.diff ?? 2) > o.skill }.map { $0.name.isEmpty ? "unnamed" : $0.name }.filter { seen.insert($0).inserted }
            return .fail("Only possible via a harder piste: " + hard.joined(separator: ", "))
        }
        // Would it work with everything open? Then say what is shut, so it can be checked or overridden.
        var open = o
        open.closed = []
        if let (_, p) = run(starts, t, open, false) {
            var seen = Set<String>()
            let shut = p.filter { o.closed.contains($0.osm) }.map { $0.name.isEmpty ? "an unnamed \($0.kind)" : $0.name }.filter { seen.insert($0).inserted }
            return .fail("No open way there. Closed on the direct route: " + shut.joined(separator: ", "))
        }
        return .fail("No connection found.")
    }

    func length(_ e: Edge) -> Double {
        let l = line(e)
        return zip(l, l.dropFirst()).reduce(0) { $0 + Router.dist($1.0, $1.1) }
    }

    private func choice(_ label: String, _ starts: [(Int, Double)], _ path: [Edge]) -> Choice {
        var metres = 0.0, piste = [0.0, 0, 0, 0]
        for e in path {
            let m = length(e)
            metres += m
            if e.kind == "piste" { piste[min(e.diff ?? 2, 3)] += m }
        }
        let lead = path.first.flatMap { f in starts.filter { $0.0 == f.from }.map(\.1).min() } ?? 0
        let total = lead + path.reduce(0.0) { $0 + Double($1.secs + ($1.wait ?? 0)) }
        let steps = steps(path)
        return Choice(label: label, total: total, edges: path, steps: steps, metres: metres,
                      lifts: steps.filter { $0.kind == "lift" }.count, piste: piste)
    }

    // The fastest route plus different ones worth offering. Empty if there is no route (route() says why).
    func choices(starts: [(Int, Double)], targets: [Int], _ o: Options) -> [Choice] {
        guard case .ok(let t, let best, _) = route(starts: starts, targets: targets, o) else { return [] }
        var first = choice("Fastest", starts, best)
        if best.isEmpty { return [first] }
        let end: Set<Int> = [best[best.count - 1].to] // "nearest toilets": compare ways to the same one
        let time = { (e: Edge) in Double(e.secs + (e.wait ?? 0)) }
        let used = Set(best.filter { $0.kind != "walk" }.map(\.id))
        let weights: [(Edge) -> Double] = [
            { time($0) + (($0.wait ?? 0) > 0 ? 1200 : 0) },                                     // fewer lifts
            { time($0) * ($0.kind == "piste" ? [1.0, 1, 4, 10][min($0.diff ?? 2, 3)] : 1) },   // gentler
            { time($0) * (used.contains($0.id) ? 1.8 : 1) },                                    // somewhere else
        ]
        first.label = "Fastest"
        var out = [first]
        for w in weights {
            guard let (_, p) = run(starts, end, o, false, w) else { continue }
            var c = choice("Another way", starts, p)
            if c.total > t * 2.5 || out.contains(where: { $0.edges.map(\.id) == p.map(\.id) }) { continue }
            if c.lifts < out.map(\.lifts).min()! { c.label = "Fewest lifts" }
            else if c.hard < out.map(\.hard).min()! - 100 { c.label = "Easiest" }
            out.append(c)
        }
        return out
    }

    func steps(_ path: [Edge]) -> [Step] {
        var out: [Step] = []
        for (i, e) in path.enumerated() {
            let s = e.secs + (e.wait ?? 0)
            if let l = out.last, l.kind == e.kind, l.name == e.name {
                out[out.count - 1].secs += e.kind == "lift" ? e.secs : s
                out[out.count - 1].last = i
                continue
            }
            out.append(Step(kind: e.kind, name: e.name, diff: e.diff, secs: s, first: i, last: i))
        }
        return out.filter { !($0.secs < 20 && $0.name.isEmpty && $0.kind != "lift") }
    }
}

struct Heap { // binary min-heap of (cost, node)
    var a: [(Double, Int)] = []
    var isEmpty: Bool { a.isEmpty }
    mutating func push(_ x: (Double, Int)) {
        a.append(x); var i = a.count - 1
        while i > 0 && a[(i - 1) / 2].0 > a[i].0 { a.swapAt(i, (i - 1) / 2); i = (i - 1) / 2 }
    }
    mutating func pop() -> (Double, Int) {
        let top = a[0], last = a.removeLast()
        if !a.isEmpty {
            a[0] = last; var i = 0
            while true {
                var m = i
                for c in [2 * i + 1, 2 * i + 2] where c < a.count && a[c].0 < a[m].0 { m = c }
                if m == i { break }
                a.swapAt(i, m); i = m
            }
        }
        return top
    }
}
