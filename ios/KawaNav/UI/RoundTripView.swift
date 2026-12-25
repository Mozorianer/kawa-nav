import KawaNavCore
import MapKit
import SwiftUI

/// What the round trip should be like: where it starts, how long, which roads, which way.
struct RoundTripView: View {
    @EnvironmentObject private var nav: NavEngine
    @Environment(\.dismiss) private var dismiss
    @AppStorage("tripKm") private var km = 120.0
    @AppStorage("tripRoads") private var roads = RoundTrip.Roads.winding
    @AppStorage("tripShape") private var shape = RoundTrip.Shape.auto
    /// Degrees, −1: any.
    @AppStorage("tripHeading") private var heading = -1
    @State private var place: MKMapItem?
    @State private var query = ""
    @State private var found: [MKMapItem] = []

    private static let headings: [(Int, LocalizedStringKey)] = [
        (-1, "Any direction"), (0, "North"), (45, "Northeast"), (90, "East"), (135, "Southeast"),
        (180, "South"), (225, "Southwest"), (270, "West"), (315, "Northwest"),
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section("Starting point") {
                    choice("My position", "location.fill", chosen: place == nil) { place = nil }
                    if let place { choice(verbatim: place.name ?? "", "mappin", chosen: true) {} }
                    HStack {
                        TextField("Search another place", text: $query).submitLabel(.search).onSubmit(search)
                        if !query.isEmpty {
                            Button("Search", action: search).foregroundStyle(Theme.accentText)
                        }
                    }
                    ForEach(found, id: \.self) { item in
                        Button {
                            place = item
                            found = []
                            query = ""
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
                Section("Direction and shape") {
                    Picker("Direction", selection: $heading) {
                        ForEach(Self.headings, id: \.0) { Text($0.1).tag($0.0) }
                    }
                    Picker("Shape", selection: $shape) {
                        Text("Automatic").tag(RoundTrip.Shape.auto)
                        Text("Triangle").tag(RoundTrip.Shape.triangle)
                        Text("Square").tag(RoundTrip.Shape.square)
                        Text("Pentagon").tag(RoundTrip.Shape.pentagon)
                        Text("Circle").tag(RoundTrip.Shape.circle)
                    }
                }
            }
            .tint(Theme.accentText)
            .navigationTitle("Round trip")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .safeAreaInset(edge: .bottom) {
                Button(start == nil ? "Waiting for your position" : "Plan the round trip", action: plan)
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(start == nil)
                    .opacity(start == nil ? 0.5 : 1)
                    .padding(16)
                    .background(.bar)
            }
        }
    }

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
