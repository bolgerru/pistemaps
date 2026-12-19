#if targetEnvironment(simulator)
import SwiftUI

#if !SWIFT_PACKAGE
extension Bundle { static var module: Bundle { .main } } // the CI Xcode project has no SwiftPM resource bundle
#endif

// Screenshot run (.github/workflows/screenshots.yml): `-demo <screen>` opens the app on that screen in test mode.
extension Model {
    func demo(_ screen: String) async {
        try? await Task.sleep(for: .seconds(2)) // the bottom sheet must be up before anything is shown on top of it
        func place(_ name: String) -> Place? { places.first { $0.name == name } }
        testMode = true
        testClock = 10 * 60
        guard let start = place("Plagne 1800") else { return }
        testPosition = [start.lat, start.lon]
        focus(start.lat, start.lon, 0.03)
        for _ in 0..<15 where updated == nil { try? await Task.sleep(for: .seconds(1)) } // closures change which routes exist
        // whichever of these is reachable with today's closures
        func showRoute() {
            for name in ["Belle Plagne", "Plagne Soleil", "Plagne Centre", "Aime-la-Plagne"] {
                if let end = place(name) { directions(to: end) }
                if plan?.steps.isEmpty == false { return }
            }
        }
        switch screen {
        case "search": query = "plagne"; detent = .large
        case "place": if let p = places.first(where: { $0.kind == "lift" && router.area($0.node) == "paradiski" }) { pick(p) }
        case "route": showRoute()
        case "navigate": showRoute(); startNavigating(); toggleAutoSki()
        case "status": panel = .status
        case "settings": panel = .settings
        case "sos": panel = .sos
        default: break
        }
    }
}
#endif
