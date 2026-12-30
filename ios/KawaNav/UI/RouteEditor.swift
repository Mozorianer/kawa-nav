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
    @StateObject private var control = MapControl()

    init(route: SavedRoute) {
        self.route = route
        _name = State(initialValue: route.name)
        _steps = State(initialValue: [RouteEdit(route.line)])
        _spurs = State(initialValue: route.line.spurs())
    }

    private var edit: RouteEdit { steps[steps.count - 1] }

    var body: some View {
        NavigationStack {
            KawaMap(control: control, contents: contents, tapped: { c in if busy == nil { tapped(c) } })
                .onAppear { control.show(ShownRoute(route.line.path, distance: 0, time: 0).polyline.boundingMapRect, animated: false) }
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

    private var contents: MapContents {
        var c = MapContents()
        // a new line for each step
        let line = edit.line, step = "\(steps.count) \(line.path.count) \(line.length)"
        c.lines.append(.init(key: "line \(step)", polyline: ShownRoute(line.path, distance: 0, time: 0).polyline))
        for spur in spurs {
            let warn = UIColor(rgb: 0xFB8C00)
            c.lines.append(.init(key: "spur \(spur.from) \(step)", polyline: ShownRoute(line.piece(from: spur.from, to: spur.to), distance: 0, time: 0).polyline,
                                 colour: warn, width: 7, edged: false))
            c.marks.append(.init(key: "cut \(spur.from)", at: place(line.point(at: (spur.from + spur.to) / 2)), image: MapArt.dot("scissors", size: 44, fill: warn, ink: .black),
                                 label: String(localized: "Cut away the way out and back")) { if busy == nil { steps.append(edit.cutting(spur)) } })
        }
        for (i, point) in edit.points.enumerated() {
            let chosen = selected == i
            c.marks.append(.init(key: "point \(i)", at: place(point), image: MapArt.number("\(i + 1)", size: chosen ? 38 : 28, fill: UIColor(rgb: chosen ? 0x80EE2D : 0x111111),
                                                                                         ink: chosen ? .black : .white),
                                 label: String(localized: "Point \(i + 1)")) { if busy == nil { selected = selected == i ? nil : i } })
        }
        if let first = line.path.first {
            c.marks.append(.init(key: "start", at: place(first), image: MapArt.dot("flag.fill", size: 30, fill: UIColor(rgb: 0x111111), ink: UIColor(rgb: 0x80EE2D)), label: String(localized: "Start")))
        }
        if let busy { c.marks.append(.init(key: "busy", at: busy, image: MapArt.dot("hourglass", size: 34, fill: UIColor(rgb: 0x111111), ink: .white))) }
        return c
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
