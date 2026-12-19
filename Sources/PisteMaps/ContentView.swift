import SwiftUI
import MapKit

struct ContentView: View {
    @StateObject private var model = Model()

    var body: some View {
        MapScreen(model: model)
            #if targetEnvironment(simulator)
            .task { if let s = UserDefaults.standard.string(forKey: "demo") { await model.demo(s) } }
            #endif
            .task {
                while !Task.isCancelled {
                    await model.refresh()
                    try? await Task.sleep(for: .seconds(180))
                }
            }
            .sheet(isPresented: .constant(true)) {
                BottomSheet(model: model)
                    .presentationDetents([.height(sheetPeek), .medium, .large], selection: $model.detent)
                    .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                    .presentationDragIndicator(.visible)
                    .interactiveDismissDisabled()
            }
    }
}

struct MapScreen: View {
    @ObservedObject var model: Model

    var body: some View {
        let closed = model.closedNow
        MapReader { proxy in
            Map(position: $model.camera) {
                if !model.testMode { UserAnnotation() }
                ForEach(model.visibleLines) { l in
                    let shut = closed.contains(l.osm)
                    MapPolyline(coordinates: l.coords)
                        .stroke(shut ? Color.gray.opacity(0.45) : l.color.opacity(model.plan == nil ? 1 : 0.35),
                                style: StrokeStyle(lineWidth: l.lift ? 2 : 3, lineCap: .round, dash: l.lift ? [6, 4] : []))
                }
                if let plan = model.plan {
                    ForEach(Array(plan.path.enumerated()), id: \.offset) { _, line in
                        MapPolyline(coordinates: line).stroke(.black, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                        MapPolyline(coordinates: line).stroke(.yellow, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    }
                    if let end = plan.path.last?.last { Marker(model.to?.name ?? "Destination", systemImage: "flag.checkered", coordinate: end).tint(.red) }
                }
                if let s = model.selected { Marker(s.name, systemImage: s.icon, coordinate: coord([s.lat, s.lon])).tint(.indigo) }
                if model.testMode, let p = model.testPosition {
                    Marker("You (test)", systemImage: "figure.skiing.downhill", coordinate: coord(p)).tint(.orange)
                }
            }
            .mapStyle(.standard(elevation: .realistic, pointsOfInterest: .excludingAll))
            .mapControls { MapCompass(); MapScaleView(); MapPitchToggle() }
            .onMapCameraChange(frequency: .onEnd) { model.region = $0.region }
            .onTapGesture { point in
                if let c = proxy.convert(point, from: .local) { model.tapped(c) }
            }
        }
        .overlay(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 10) {
                RoundButton(icon: "cross.case.fill", label: "Emergency", tint: .red) { model.panel = .sos }
                RoundButton(icon: "location.fill", label: "Show my position", tint: .blue) {
                    if let p = model.position { model.focus(p[0], p[1]) }
                }
                if model.testMode {
                    Text("TEST \(Clock.label(model.testClock))").font(.caption.bold()).padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.orange, in: Capsule()).foregroundStyle(.black)
                }
            }
            .padding()
        }
    }
}

struct RoundButton: View {
    let icon: String, label: String
    let tint: Color
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.title3).foregroundStyle(tint).frame(width: 48, height: 48).background(.regularMaterial, in: Circle())
        }
        .accessibilityLabel(label)
    }
}
