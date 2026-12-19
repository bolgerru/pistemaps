import Foundation

// Foundation-only logic (status rules, clock, route following) so it can be tested off-device: see tests/check.swift.

enum Clock {
    static let paris: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Paris")!
        return c
    }()
    static func minutes(_ d: Date) -> Int { paris.component(.hour, from: d) * 60 + paris.component(.minute, from: d) }
    static func minutes(_ hhmm: String) -> Int {
        let p = hhmm.split(separator: ":").compactMap { Int($0) }
        return p.count == 2 ? p[0] * 60 + p[1] : 0
    }
    static func label(_ m: Int) -> String { String(format: "%02d:%02d", (m / 60) % 24, m % 60) }
    static func within(_ hours: [String]?, _ now: Int) -> Bool {
        let h = hours ?? ["09:00", "16:30"]
        return now >= minutes(h[0]) && now < minutes(h[1])
    }
}

// Model of status.json (written by data/status.mjs).
struct StatusRules: Decodable {
    struct Lumiplay: Decodable { let url: String; let rules: [String: [Int]] }
    struct Itinemap: Decodable { let base: String; let lifts: [String: [Int]]; let tracks: [String: [Int]] }
    struct Patrol: Decodable { let name: String, phone: String; let lat: Double, lon: Double }
    let lumiplay: Lumiplay
    let itinemap: Itinemap
    let hours: [String: [String]]
    let patrol: [Patrol]
}

struct LumiplayFeed: Decodable {
    struct Message: Decodable { let content: String? }
    struct Item: Decodable {
        let id: Int
        let openingStatus: String?
        let message: Message?
        let waiting: Double?
    }
    let items: [Item]
}

struct ItinemapItem: Decodable {
    let id: Int
    let opened: Bool
    let openedScheduled: Bool?
    let onFieldMessage: String?
    let waitingTime: Double?
    let groomed: Bool?
    enum Keys: String, CodingKey { case id, opened, openedScheduled, onFieldMessage, waitingTime, groomed }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: Keys.self)
        id = try c.decode(Int.self, forKey: .id)
        opened = try c.decode(Bool.self, forKey: .opened)
        // Extras are best effort: an unexpected type must not lose the whole feed.
        openedScheduled = try? c.decode(Bool.self, forKey: .openedScheduled)
        onFieldMessage = try? c.decode(String.self, forKey: .onFieldMessage)
        waitingTime = try? c.decode(Double.self, forKey: .waitingTime)
        groomed = try? c.decode(Bool.self, forKey: .groomed)
    }
}

struct Condition { var closed = false; var note: String?; var wait: Int?; var groomed = false }

struct Snapshot<T> { let items: [T]; let fetched: Date }

// Feeds say "closed" for everything after the lifts stop for the day. So outside an item's opening hours
// (at the time it was fetched) only real closures count, not end-of-day ones.
func conditions(_ rules: StatusRules, lumiplay: Snapshot<LumiplayFeed.Item>?, lifts: Snapshot<ItinemapItem>?, tracks: Snapshot<ItinemapItem>?) -> [Int: Condition] {
    var out = [Int: Condition]()
    func add(_ osm: Int, _ closed: Bool, _ note: String?, _ wait: Double?, _ groomed: Bool) {
        var c = out[osm] ?? Condition()
        c.closed = c.closed || closed
        if c.note == nil, let n = note, !n.isEmpty { c.note = n }
        if let w = wait, w > 0 { c.wait = max(c.wait ?? 0, Int(w)) }
        c.groomed = c.groomed || groomed
        out[osm] = c
    }
    if let s = lumiplay {
        for i in s.items {
            guard let status = i.openingStatus else { continue }
            for osm in rules.lumiplay.rules["\(i.id)"] ?? [] {
                let note = i.message?.content
                var closed = status != "OPEN"
                if !Clock.within(rules.hours["\(osm)"], Clock.minutes(s.fetched)) {
                    let n = (note ?? "").uppercased()
                    let realReason = !n.isEmpty && n != "CLOSED" && !["FOR THE DAY", "OPEN", "GROOM"].contains { n.contains($0) }
                    closed = status == "OUT_OF_PERIOD" || status == "CLOSED_CONTEST" || (status == "CLOSED" && realReason)
                }
                add(osm, closed, note, i.waiting, false)
            }
        }
    }
    for (snap, map) in [(lifts, rules.itinemap.lifts), (tracks, rules.itinemap.tracks)] {
        guard let s = snap else { continue }
        for i in s.items {
            for osm in map["\(i.id)"] ?? [] {
                let open = Clock.within(rules.hours["\(osm)"], Clock.minutes(s.fetched)) ? i.opened : (i.opened || i.openedScheduled == true)
                add(osm, !open, i.onFieldMessage, i.waitingTime, i.groomed == true)
            }
        }
    }
    return out
}

// Following a planned route from GPS fixes.
struct Follower {
    let lines: [[[Double]]] // one polyline per route edge
    var index = 0

    static func distance(_ p: [Double], _ line: [[Double]]) -> Double {
        let ky = 111320.0, kx = ky * cos(p[0] * .pi / 180)
        var best = Double.infinity
        for i in 0..<line.count {
            let a = line[i], b = line[min(i + 1, line.count - 1)]
            let ax = (a[1] - p[1]) * kx, ay = (a[0] - p[0]) * ky
            let dx = (b[1] - a[1]) * kx, dy = (b[0] - a[0]) * ky
            let t = dx == 0 && dy == 0 ? 0 : max(0, min(1, -(ax * dx + ay * dy) / (dx * dx + dy * dy)))
            best = min(best, hypot(ax + t * dx, ay + t * dy))
        }
        return best
    }

    // Returns false when the position is more than 80 m from what is left of the route.
    mutating func update(_ p: [Double]) -> Bool {
        if lines.isEmpty { return true }
        // Look a few edges ahead first so a route that crosses itself does not jump to the later pass.
        for window in [index..<min(index + 8, lines.count), index..<lines.count] {
            let best = window.map { ($0, Follower.distance(p, lines[$0])) }.min { $0.1 < $1.1 }!
            if best.1 <= 80 { index = best.0; return true }
        }
        return false
    }

    func arrived(_ p: [Double]) -> Bool {
        guard let end = lines.last?.last else { return true }
        return index >= lines.count - 2 && Follower.distance(p, [end]) < 40
    }
}
