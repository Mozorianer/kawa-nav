import KawaNavCore
import MapKit
import SwiftUI

/// What the trip should be like: a round trip or one to a place, the places it has to pass, how long, which
/// roads, which way.
struct RoundTripView: View {
    private enum Kind: String { case round, there }

    /// Not observed: the form must not be drawn anew while a menu is open.
    let nav: NavEngine
    @State private var located = false
    @Environment(\.dismiss) private var dismiss
    @AppStorage("tripKind") private var kind = Kind.round
    @AppStorage("tripKm") private var km = 120.0
    /// Longer than the direct way, 0: as the roads come.
    @AppStorage("tripExtraKm") private var extraKm = 30.0
    @AppStorage("tripRoads") private var roads = RoundTrip.Roads.winding
    @AppStorage("tripShape") private var shape = RoundTrip.Shape.auto
    /// Degrees, −1: any.
    @AppStorage("tripHeading") private var heading = -1
    @AppStorage("tripKeepOrder") private var keepOrder = false
    @State private var avoidRough: Bool
    @State private var avoidObstacles: Bool
    @State private var places: NavEngine.TripPlaces

    init(nav: NavEngine) {
        self.nav = nav
        _avoidRough = State(initialValue: nav.avoidRough)
        _avoidObstacles = State(initialValue: nav.avoidObstacles)
        var places = nav.lastPlaces
        if BikeSession.demo, let form = UserDefaults.standard.string(forKey: "demoTrip") {
            places = NavEngine.demoPlaces
            if form == "there" { places.stops.removeLast() }
        }
        _places = State(initialValue: nav.shared ?? places)
    }

    private var isRound: Bool { kind == .round }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Kind of trip", selection: $kind) {
                        Text("Round trip").tag(Kind.round)
                        Text("To a place").tag(Kind.there)
                    }
                    .pickerStyle(.segmented)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
                OfflineMapsHint()
                Section("Starting point") {
                    if let start = places.start {
                        PlaceRow(place: start, icon: "location.fill") { places.start = nil }
                    } else {
                        Label { Text("My position") } icon: { Image(systemName: "location.fill").foregroundStyle(Theme.accentText) }
                        PlaceField(nav: nav, prompt: "Search another place") { places.start = $0 }
                    }
                }
                if !isRound {
                    Section("Destination") {
                        if let end = places.end {
                            PlaceRow(place: end, icon: "flag.checkered") { places.end = nil }
                        } else {
                            PlaceField(nav: nav, prompt: "Where to?") { places.end = $0 }
                        }
                    }
                }
                stops
                length
                Section {
                    Picker("Roads", selection: $roads) {
                        Text("Winding").tag(RoundTrip.Roads.winding)
                        Text("Mixed").tag(RoundTrip.Roads.mixed)
                        Text("Quick").tag(RoundTrip.Roads.quick)
                    }
                    .pickerStyle(.segmented)
                    // Apple says nothing about the surface
                    if nav.maps.graph != nil {
                        Toggle("Avoid cobblestones and rough roads", isOn: $avoidRough)
                            .onChange(of: avoidRough) { nav.avoidRough = avoidRough }
                        Toggle("Avoid speed bumps, fords, level crossings", isOn: $avoidObstacles)
                            .onChange(of: avoidObstacles) { nav.avoidObstacles = avoidObstacles }
                    }
                } header: { Text("Roads") } footer: {
                    Text("With an offline map of the region KawaNav looks for winding, paved roads itself. Without one it compares several of Apple's routes, and nothing is known about gravel or cobblestones.")
                }
                // with places to pass, they say where it leads
                if isRound && places.stops.isEmpty {
                    Section("Direction") {
                        CompassPicker(heading: $heading).frame(maxWidth: .infinity)
                    }
                    Section {
                        Picker("Shape", selection: $shape) {
                            Text("Automatic").tag(RoundTrip.Shape.auto)
                            Text("Triangle").tag(RoundTrip.Shape.triangle)
                            Text("Square").tag(RoundTrip.Shape.square)
                            Text("Pentagon").tag(RoundTrip.Shape.pentagon)
                            Text("Circle").tag(RoundTrip.Shape.circle)
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.immediately)
            .onReceive(nav.$located) { located = $0 }
            .onAppear {
                // a shared route: its places in their order, no detour but the rider's
                guard nav.shared != nil else { return }
                nav.shared = nil
                kind = .there
                keepOrder = true
                extraKm = 0
            }
            .tint(Theme.accentText)
            .navigationTitle("Plan a trip")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .safeAreaInset(edge: .bottom) {
                Button(button, action: plan)
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(!ready)
                    .opacity(ready ? 1 : 0.5)
                    .padding(16)
                    .background(.bar)
            }
        }
    }

    private var stops: some View {
        Section {
            ForEach(places.stops) { stop in
                PlaceRow(place: stop, icon: "mappin") { places.stops.removeAll { $0.id == stop.id } }
            }
            .onMove { places.stops.move(fromOffsets: $0, toOffset: $1) }
            if places.stops.count < RoundTrip.mostStops {
                PlaceField(nav: nav, prompt: "Add a stop") { place in
                    if !places.stops.contains(where: { $0.id == place.id }) { places.stops.append(place) }
                }
            }
            if places.stops.count > 1 { Toggle("Keep this order", isOn: $keepOrder) }
        } header: { Text("Stops") } footer: {
            if places.stops.count > 1 {
                Text(keepOrder ? "Hold a stop and drag it to change the order." : "The trip leads through every stop, in the shortest order.")
            } else {
                Text("Up to \(RoundTrip.mostStops) places the trip has to lead through.")
            }
        }
    }

    @ViewBuilder private var length: some View {
        if isRound {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(Format.distance(km * 1000)).font(Theme.numbers(34)).foregroundStyle(Theme.accentText)
                    Slider(value: $km, in: 20...400, step: 10) { Text("Length") }
                }
            } header: { Text("Length") } footer: {
                if !places.stops.isEmpty { Text("The stops come first: when they need more, the trip gets longer.") }
            }
        } else {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Group {
                        if extraKm > 0 { Text(verbatim: "+" + Format.distance(extraKm * 1000)) } else { Text("No detour asked for") }
                    }
                    .font(extraKm > 0 ? Theme.numbers(34) : .title2.bold()).foregroundStyle(Theme.accentText)
                    Slider(value: $extraKm, in: 0...200, step: 10) { Text("Detour") }
                }
            } header: { Text("Detour") } footer: {
                Text(extraKm > 0 ? "About so much longer than the quickest way, for better roads." : "Only the kind of roads decides how long it gets.")
            }
        }
    }

    private var ready: Bool { start != nil && (isRound || places.end != nil) }

    private var button: LocalizedStringKey {
        if places.start == nil && !located { return "Waiting for your position" }
        return isRound ? "Plan the round trip" : places.end == nil ? "Choose a destination" : "Plan the route"
    }

    private var start: Coordinate? {
        if let start = places.start { return NavEngine.core(start.coordinate) }
        return located ? nav.location.map { NavEngine.core($0.coordinate) } : nil
    }

    private func plan() {
        guard let start else { return }
        var trip = RoundTrip.Request(start: start, lengthM: km * 1000)
        trip.roads = roads
        trip.seed = UInt64.random(in: 0...1_000_000)
        trip.vias = places.stops.map { NavEngine.core($0.coordinate) }
        trip.keepOrder = keepOrder
        nav.lastPlaces = places
        var places = places
        if isRound {
            places.end = nil
            trip.shape = shape
            trip.heading = heading < 0 ? nil : Double(heading)
        } else {
            trip.end = places.end.map { NavEngine.core($0.coordinate) }
            trip.extraM = extraKm > 0 ? extraKm * 1000 : nil
        }
        nav.plan(trip, places: places)
        dismiss()
    }
}

/// A place chosen, with a button to take it away.
private struct PlaceRow: View {
    let place: SavedPlace
    let icon: String
    let remove: () -> Void

    var body: some View {
        HStack {
            Label {
                VStack(alignment: .leading) {
                    Text(verbatim: place.name).foregroundStyle(Theme.ink)
                    if !place.detail.isEmpty {
                        Text(verbatim: place.detail).font(.footnote).foregroundStyle(Theme.inkSecondary).lineLimit(1)
                    }
                }
            } icon: { Image(systemName: icon).foregroundStyle(Theme.accentText) }
            Spacer()
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(Theme.inkSecondary)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(Text("Remove \(place.name)"))
        }
    }
}

/// Searches a place, or takes one from the map.
struct PlaceField: View {
    let nav: NavEngine
    let prompt: LocalizedStringKey
    let choose: (SavedPlace) -> Void
    @State private var query = ""
    @State private var found: [PlaceHit] = []
    @State private var busy = false
    /// What was last searched for, not only typed.
    @State private var asked = ""
    @State private var nothing = false
    @State private var onMap = false
    @FocusState private var typing: Bool

    var body: some View {
        HStack {
            TextField(prompt, text: $query).submitLabel(.search).focused($typing).onSubmit(search)
            if query.isEmpty {
                Button { onMap = true } label: {
                    Image(systemName: "map").foregroundStyle(Theme.accentText).frame(width: 44, height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text("Choose on the map"))
            } else {
                Button("Search", action: search).buttonStyle(.borderless).foregroundStyle(Theme.accentText)
            }
        }
        .onChange(of: query) {
            nothing = false
            if query.isEmpty { found = [] }
        }
        // the maps on the phone answer while it is typed
        .task(id: query) {
            guard typing, query != asked, !query.isEmpty else { return }
            try? await Task.sleep(for: .seconds(0.15))
            guard !Task.isCancelled else { return }
            let own = Array(await nav.findOffline(query).prefix(6))
            if !Task.isCancelled { found = own }
        }
        .sheet(isPresented: $onMap) { MapPicker(nav: nav, choose: choose) }
        if busy && found.isEmpty { ProgressView() }
        if nothing {
            Text(nav.maps.sheets.isEmpty ? "Nothing found. With an offline map the search works without a network too." : "Nothing found")
                .font(.footnote).foregroundStyle(Theme.inkSecondary)
        }
        ForEach(found) { hit in
            Button {
                choose(hit.place)
                found = []
                query = ""
                typing = false
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: hit.symbol).foregroundStyle(Theme.accentText).frame(width: 24)
                    VStack(alignment: .leading) {
                        Text(verbatim: hit.place.name).foregroundStyle(Theme.ink)
                        if !hit.place.detail.isEmpty {
                            Text(verbatim: hit.place.detail).font(.footnote).foregroundStyle(Theme.inkSecondary).lineLimit(1)
                        }
                    }
                }
            }
        }
    }

    private func search() {
        typing = false
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        asked = query
        busy = true
        Task { @MainActor in
            let own = await nav.findOffline(text)
            if !own.isEmpty { found = Array(own.prefix(8)) }
            let all = await nav.withApple(own, text)
            busy = false
            guard asked == query else { return } // typed on
            found = Array(all.prefix(8))
            nothing = found.isEmpty
        }
    }
}

/// The map under a cross: what lies there is taken.
private struct MapPicker: View {
    let nav: NavEngine
    let choose: (SavedPlace) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var control = MapControl()
    @State private var center: CLLocationCoordinate2D?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            KawaMap(control: control, moved: { c in DispatchQueue.main.async { center = c } })
                .onAppear { control.showRider(animated: false) }
                .overlay {
                    Image(systemName: "plus").font(.title.weight(.bold)).foregroundStyle(.white)
                        .padding(8).background(Theme.accentText.opacity(0.85), in: Circle()).allowsHitTesting(false)
                }
                .safeAreaInset(edge: .bottom) {
                    Button("Take this point", action: take).buttonStyle(PrimaryButtonStyle())
                        .disabled(center == nil || busy).padding(16).background(.bar)
                }
                .navigationTitle("Move the map")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .tint(Theme.accentText)
    }

    private func take() {
        guard let c = center else { return }
        busy = true
        Task { @MainActor in
            choose(await nav.place(at: c))
            dismiss()
        }
    }
}

/// The direction of the trip on a compass: a tap or a drag on the ring takes one, the middle any.
private struct CompassPicker: View {
    @Binding var heading: Int
    private static let short: [LocalizedStringKey] = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
    private static let names: [LocalizedStringKey] = ["North", "Northeast", "East", "Southeast", "South", "Southwest", "West", "Northwest"]
    private let size = 220.0

    private var name: LocalizedStringKey { heading < 0 ? "Any direction" : Self.names[heading / 45 % 8] }

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                Circle().fill(Theme.ink.opacity(0.06))
                ForEach(0..<72, id: \.self) { i in
                    Capsule().fill(Theme.inkSecondary.opacity(i % 9 == 0 ? 0.9 : 0.35))
                        .frame(width: 2, height: i % 9 == 0 ? 10 : 5)
                        .offset(y: 6 - size / 2 + 4)
                        .rotationEffect(.degrees(Double(i) * 5))
                }
                if heading >= 0 {
                    Sector().fill(Theme.accent.opacity(0.35)).rotationEffect(.degrees(Double(heading)))
                }
                ForEach(0..<8, id: \.self) { i in
                    let angle = Double(i) * .pi / 4, chosen = heading == i * 45
                    Text(Self.short[i])
                        .font(i % 2 == 0 ? .title3.bold() : .subheadline.weight(.semibold))
                        .foregroundStyle(chosen ? Theme.onAccent : Theme.ink)
                        .frame(width: 40, height: 40)
                        .background(chosen ? Theme.accent : .clear, in: Circle())
                        .offset(x: sin(angle) * (size / 2 - 36), y: -cos(angle) * (size / 2 - 36))
                }
                Text("Any").font(.subheadline.weight(.semibold))
                    .foregroundStyle(heading < 0 ? Theme.onAccent : Theme.ink)
                    .frame(width: 64, height: 64)
                    .background(heading < 0 ? Theme.accent : Theme.surface, in: Circle())
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
            .gesture(SpatialTapGesture().onEnded { choose($0.location, middle: true) })
            .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { choose($0.location, middle: false) })
            Text(name).font(.headline).foregroundStyle(Theme.accentText)
        }
        .padding(.vertical, 6)
        .sensoryFeedback(.selection, trigger: heading)
        .accessibilityElement()
        .accessibilityLabel(Text("Direction"))
        .accessibilityValue(Text(name))
        .accessibilityAdjustableAction { way in
            let i = heading < 0 ? 0 : heading / 45 + 1 // 0 is any
            let next = (i + (way == .increment ? 1 : 8)) % 9
            heading = next == 0 ? -1 : (next - 1) * 45
        }
    }

    private func choose(_ p: CGPoint, middle: Bool) {
        let x = p.x - size / 2, y = p.y - size / 2
        if hypot(x, y) < 34 {
            if middle { heading = -1 }
            return
        }
        let degrees = atan2(x, -y) * 180 / .pi
        heading = (Int((degrees / 45).rounded()) + 8) % 8 * 45
    }

    /// An eighth of the circle, to the north.
    private struct Sector: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            let c = CGPoint(x: r.midX, y: r.midY)
            p.move(to: c)
            p.addArc(center: c, radius: r.width / 2, startAngle: .degrees(-112.5), endAngle: .degrees(-67.5), clockwise: false)
            p.closeSubpath()
            return p
        }
    }
}
