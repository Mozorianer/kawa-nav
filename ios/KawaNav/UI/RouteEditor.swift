import KawaNavCore
import MapKit
import SwiftUI

/// Changes a route on the map. Its points can be moved and taken out, a tap on a road leads the route along
/// there, and pieces that only go out and back are offered for cutting.
struct RouteEditor: View {
    @EnvironmentObject private var nav: NavEngine
    @Environment(\.dismiss) private var dismiss
    let route: SavedRoute
    @State private var name: String
    /// After each change, the first is the route as it was.
    @State private var steps: [RouteEdit]
    @State private var spurs: [LineRoute.Spur]
    @State private var selected: Int?
    @State private var busy: CLLocationCoordinate2D?
    @State private var problem = false
    @State private var camera: MapCameraPosition

    init(route: SavedRoute) {
        self.route = route
        _name = State(initialValue: route.name)
        _steps = State(initialValue: [RouteEdit(route.line)])
        _spurs = State(initialValue: route.line.spurs())
        let r = ShownRoute(route.line.path, distance: 0, time: 0).polyline.boundingMapRect
        _camera = State(initialValue: .rect(r.insetBy(dx: -r.width * 0.1 - 1000, dy: -r.height * 0.1 - 1000)))
    }

    private var edit: RouteEdit { steps[steps.count - 1] }

    var body: some View {
        NavigationStack {
            MapReader { map in
                Map(position: $camera) { content }
                    .onTapGesture { point in
                        if busy == nil, let c = map.convert(point, from: .local) { tapped(c) }
                    }
            }
            .safeAreaInset(edge: .bottom) { panel }
            .navigationTitle("Change the route")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).disabled(busy != nil) }
            }
        }
        .tint(Theme.accentText)
        .onChange(of: steps.count) {
            spurs = edit.line.spurs()
            selected = nil
            problem = false
        }
    }

    @MapContentBuilder private var content: some MapContent {
        UserAnnotation()
        MapPolyline(ShownRoute(edit.line.path, distance: 0, time: 0).polyline).stroke(Theme.accentText, lineWidth: 6)
        ForEach(spurs, id: \.from) { spur in
            MapPolyline(ShownRoute(edit.line.piece(from: spur.from, to: spur.to), distance: 0, time: 0).polyline)
                .stroke(Theme.warnFill, lineWidth: 7)
            Annotation("", coordinate: place(edit.line.point(at: (spur.from + spur.to) / 2))) {
                Button { if busy == nil { steps.append(edit.cutting(spur)) } } label: {
                    Image(systemName: "scissors").font(.headline).foregroundStyle(.black)
                        .frame(width: 44, height: 44).background(Theme.warnFill, in: Circle())
                        .overlay(Circle().stroke(.white, lineWidth: 2))
                }
                .accessibilityLabel(Text("Cut away the way out and back"))
            }
        }
        ForEach(Array(edit.points.enumerated()), id: \.offset) { i, point in
            Annotation("", coordinate: place(point)) {
                Button { if busy == nil { selected = selected == i ? nil : i } } label: {
                    Text("\(i + 1)").font(.footnote.bold()).foregroundStyle(selected == i ? .black : .white)
                        .frame(width: selected == i ? 38 : 28, height: selected == i ? 38 : 28)
                        .background(selected == i ? Theme.accent : Color.black.opacity(0.8), in: Circle())
                        .overlay(Circle().stroke(.white, lineWidth: 2))
                        .frame(width: 44, height: 44).contentShape(Circle())
                }
                .accessibilityLabel(Text("Point \(i + 1)"))
            }
        }
        if let first = edit.line.path.first {
            Marker("Start", systemImage: "flag.fill", coordinate: place(first)).tint(Theme.accentText)
        }
        if let busy { Marker("", systemImage: "hourglass", coordinate: busy).tint(Theme.accentText) }
    }

    private var hint: LocalizedStringKey {
        if problem { return "No road found there. Tap another place." }
        if let selected { return "Point \(selected + 1): tap its new place on the map, or take it out." }
        if !spurs.isEmpty { return "Orange: the route only goes out and back there. The scissors cut it away." }
        return "Tap a point to move it or take it out. Tap a road to lead the route along there."
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Name", text: $name)
                .font(.headline)
                .submitLabel(.done)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(Theme.ink.opacity(0.08), in: Capsule())
            Text(hint).font(.footnote).foregroundStyle(problem ? Theme.danger : Theme.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text(Format.distance(edit.line.length)).font(Theme.numbers(26)).foregroundStyle(Theme.accentText)
                if busy != nil { ProgressView() }
                Spacer()
                if let i = selected {
                    Button(role: .destructive) { takeOut(i) } label: { Label("Take out", systemImage: "trash").frame(minHeight: 32) }
                } else {
                    Button { steps.append(edit.reversed) } label: { Image(systemName: "arrow.left.arrow.right").frame(width: 32, height: 32) }
                        .accessibilityLabel(Text("Ride it the other way round"))
                }
                Button { steps.removeLast() } label: { Label("Undo", systemImage: "arrow.uturn.backward").frame(minHeight: 32) }
                    .disabled(steps.count < 2)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .disabled(busy != nil)
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .padding(12)
    }

    private func place(_ c: Coordinate) -> CLLocationCoordinate2D { .init(latitude: c.latitude, longitude: c.longitude) }

    private func tapped(_ c: CLLocationCoordinate2D) {
        let to = NavEngine.core(c), now = edit
        if let i = selected {
            change(at: c, now.stops(moving: i, to: to)) { now.moving(i, to: to, $0) }
        } else {
            change(at: c, now.stops(through: to)) { now.leading(through: to, $0) }
        }
    }

    private func takeOut(_ i: Int) {
        let now = edit
        change(at: place(now.points[i]), now.stops(without: i)) { now.without(i, $0) }
    }

    private func change(at c: CLLocationCoordinate2D, _ stops: [Coordinate], _ apply: @escaping ([RoundTrip.Way]) -> RouteEdit) {
        busy = c
        problem = false
        Task { @MainActor in
            let ways = await nav.ways(along: stops)
            busy = nil
            if let ways { steps.append(apply(ways)) } else { problem = true }
        }
    }

    private func save() {
        var r = route
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { r.name = title }
        r.line = edit.line
        nav.change(r)
        dismiss()
    }
}
