import KawaNavCore
import MapKit
import SwiftUI

/// Changes a route on the map: a tap on a road leads the route along there.
struct RouteEditor: View {
    @EnvironmentObject private var nav: NavEngine
    @Environment(\.dismiss) private var dismiss
    let route: SavedRoute
    @State private var name: String
    /// The line after each change, the first is the one before.
    @State private var lines: [LineRoute]
    @State private var tapped: CLLocationCoordinate2D?
    @State private var problem = false
    @State private var camera: MapCameraPosition

    init(route: SavedRoute) {
        self.route = route
        _name = State(initialValue: route.name)
        _lines = State(initialValue: [route.line])
        let r = ShownRoute(route.line.path, distance: 0, time: 0).polyline.boundingMapRect
        _camera = State(initialValue: .rect(r.insetBy(dx: -r.width * 0.1 - 1000, dy: -r.height * 0.1 - 1000)))
    }

    private var line: LineRoute { lines[lines.count - 1] }

    var body: some View {
        NavigationStack {
            MapReader { map in
                Map(position: $camera) {
                    UserAnnotation()
                    MapPolyline(ShownRoute(line.path, distance: 0, time: 0).polyline).stroke(Theme.accentText, lineWidth: 6)
                    if let tapped { Marker("", systemImage: "hourglass", coordinate: tapped).tint(Theme.accentText) }
                    if let first = line.path.first {
                        Marker("Start", systemImage: "flag.fill", coordinate: .init(latitude: first.latitude, longitude: first.longitude))
                            .tint(Theme.accentText)
                    }
                }
                .onTapGesture { point in
                    if tapped == nil, let c = map.convert(point, from: .local) { lead(through: c) }
                }
            }
            .safeAreaInset(edge: .bottom) { panel }
            .navigationTitle("Change the route")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).disabled(tapped != nil) }
            }
        }
        .tint(Theme.accentText)
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Name", text: $name)
                .font(.headline)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(Theme.ink.opacity(0.08), in: Capsule())
            Text(problem ? "No road found there. Tap another place." : "Tap a road on the map: the route then leads along there.")
                .font(.footnote).foregroundStyle(problem ? Theme.danger : Theme.inkSecondary)
            HStack {
                Text(Format.distance(line.length)).font(Theme.numbers(26)).foregroundStyle(Theme.accentText)
                if tapped != nil { ProgressView() }
                Spacer()
                Button { lines.append(line.reversed) } label: { Image(systemName: "arrow.left.arrow.right").frame(width: 32, height: 32) }
                    .accessibilityLabel(Text("Ride it the other way round"))
                Button { lines.removeLast() } label: { Label("Undo", systemImage: "arrow.uturn.backward").frame(minHeight: 32) }
                    .disabled(lines.count < 2)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .disabled(tapped != nil)
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .padding(12)
    }

    private func lead(through c: CLLocationCoordinate2D) {
        tapped = c
        problem = false
        Task { @MainActor in
            if let changed = await nav.lead(line, through: NavEngine.core(c)) { lines.append(changed) } else { problem = true }
            tapped = nil
        }
    }

    private func save() {
        var r = route
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { r.name = title }
        r.line = line
        nav.change(r)
        dismiss()
    }
}
