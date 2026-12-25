import KawaNavCore
import MapKit
import SwiftUI

/// What the round trip should be like: where it starts, how long, which roads, which way.
struct RoundTripView: View {
    /// Not observed: the form must not be drawn anew while a menu is open.
    let nav: NavEngine
    @State private var located = false
    @AppStorage(SurfaceCheck.key) private var noGravel = false
    @FocusState private var typing: Bool
    @Environment(\.dismiss) private var dismiss
    @AppStorage("tripKm") private var km = 120.0
    @AppStorage("tripRoads") private var roads = RoundTrip.Roads.winding
    @AppStorage("tripShape") private var shape = RoundTrip.Shape.auto
    /// Degrees, −1: any.
    @AppStorage("tripHeading") private var heading = -1
    @State private var place: MKMapItem?
    @State private var query = ""
    @State private var found: [MKMapItem] = []

    init(nav: NavEngine) { self.nav = nav }

    var body: some View {
        NavigationStack {
            Form {
                Section("Starting point") {
                    choice("My position", "location.fill", chosen: place == nil) { place = nil }
                    if let place { choice(verbatim: place.name ?? "", "mappin", chosen: true) {} }
                    HStack {
                        TextField("Search another place", text: $query).submitLabel(.search).focused($typing).onSubmit(search)
                        if !query.isEmpty {
                            Button("Search", action: search).foregroundStyle(Theme.accentText)
                        }
                    }
                    ForEach(found, id: \.self) { item in
                        Button {
                            place = item
                            found = []
                            query = ""
                            typing = false
                        } label: {
                            VStack(alignment: .leading) {
                                Text(item.name ?? "").foregroundStyle(Theme.ink)
                                Text(item.placemark.title ?? "").font(.footnote).foregroundStyle(Theme.inkSecondary).lineLimit(1)
                            }
                        }
                    }
                }
                Section("Length") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(Format.distance(km * 1000)).font(Theme.numbers(34)).foregroundStyle(Theme.accentText)
                        Slider(value: $km, in: 20...400, step: 10) { Text("Length") }.tint(Theme.accentText)
                    }
                }
                Section {
                    Picker("Roads", selection: $roads) {
                        Text("Winding").tag(RoundTrip.Roads.winding)
                        Text("Mixed").tag(RoundTrip.Roads.mixed)
                        Text("Quick").tag(RoundTrip.Roads.quick)
                    }
                    .pickerStyle(.segmented)
                } header: { Text("Roads") } footer: {
                    Text("Winding compares several of Apple's routes and takes the one with the most bends, without motorways where possible.")
                }
                Section {
                    Toggle("Avoid gravel", isOn: $noGravel)
                } footer: {
                    Text("Apple does not say how a road is paved, OpenStreetMap does. With this on, planned and imported routes go to overpass-api.de, a server of the OpenStreetMap community, which sees the route and your IP address. Roads nobody has described there stay unknown.")
                }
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
            .scrollDismissesKeyboard(.immediately)
            .onReceive(nav.$located) { located = $0 }
            .tint(Theme.accentText)
            .navigationTitle("Round trip")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .safeAreaInset(edge: .bottom) {
                Button(ready ? "Plan the round trip" : "Waiting for your position", action: plan)
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(!ready)
                    .opacity(ready ? 1 : 0.5)
                    .padding(16)
                    .background(.bar)
            }
        }
    }

    private var ready: Bool { place != nil || located }

    private var start: Coordinate? { (place?.placemark.coordinate ?? nav.location?.coordinate).map(NavEngine.core) }

    private func choice(_ title: LocalizedStringKey, _ icon: String, chosen: Bool, action: @escaping () -> Void) -> some View {
        choice(Text(title), icon, chosen, action)
    }

    private func choice(verbatim title: String, _ icon: String, chosen: Bool, action: @escaping () -> Void) -> some View {
        choice(Text(verbatim: title), icon, chosen, action)
    }

    private func choice(_ title: Text, _ icon: String, _ chosen: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label { title.foregroundStyle(Theme.ink) } icon: { Image(systemName: icon).foregroundStyle(Theme.accentText) }
                Spacer()
                if chosen { Image(systemName: "checkmark").foregroundStyle(Theme.accentText) }
            }
        }
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func search() {
        typing = false
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        if let c = nav.location?.coordinate {
            request.region = MKCoordinateRegion(center: c, latitudinalMeters: 200_000, longitudinalMeters: 200_000)
        }
        Task { @MainActor in
            found = Array(((try? await MKLocalSearch(request: request).start())?.mapItems ?? []).prefix(6))
        }
    }

    private func plan() {
        guard let start else { return }
        var trip = RoundTrip.Request(start: start, lengthM: km * 1000)
        trip.roads = roads
        trip.shape = shape
        trip.heading = heading < 0 ? nil : Double(heading)
        trip.seed = UInt64.random(in: 0...1_000_000)
        nav.plan(trip, name: place?.name)
        dismiss()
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
