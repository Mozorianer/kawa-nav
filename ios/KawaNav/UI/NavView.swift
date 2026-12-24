import KawaNavCore
import MapKit
import SwiftUI

/// Navigation: search a place, see the route, ride it. The next maneuver shows here, on the dash and
/// on CarPlay.
struct NavView: View {
    @EnvironmentObject private var nav: NavEngine
    @State private var query = ""
    @State private var camera: MapCameraPosition = .userLocation(fallback: .automatic)

    var body: some View {
        NavigationStack {
            Group {
                if nav.consent {
                    content
                } else {
                    ConsentView()
                }
            }
            .background(Theme.bg)
            .navigationTitle("Navigation")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            if nav.phase == .navigating || nav.phase == .arrived { ManeuverBar() }
            Map(position: $camera) {
                UserAnnotation()
                if let route = nav.route {
                    MapPolyline(route.polyline).stroke(Theme.accentText, lineWidth: 6)
                }
                if let place = nav.destination {
                    Marker(place.name, coordinate: place.coordinate)
                }
            }
            .mapControls {
                MapUserLocationButton()
                MapCompass()
            }
            .onChange(of: nav.route?.polyline) { _, line in
                // a new route while riding must not take the map away from the rider
                if let line, nav.phase != .navigating { camera = .rect(line.boundingMapRect.insetBy(dx: -2000, dy: -2000)) }
            }
            .onChange(of: nav.phase) { _, phase in
                if phase == .navigating { camera = .userLocation(followsHeading: true, fallback: .automatic) }
                keepScreenOn(phase == .navigating)
            }
            bottom
        }
        .onAppear {
            nav.watchPosition()
            keepScreenOn(nav.phase == .navigating)
        }
        .onDisappear {
            nav.unwatchPosition()
            keepScreenOn(false)
        }
    }

    /// The map stays visible on the handlebar while riding.
    private func keepScreenOn(_ on: Bool) {
        UIApplication.shared.isIdleTimerDisabled = on
    }

    @ViewBuilder private var bottom: some View {
        switch nav.phase {
        case .idle, .planning:
            VStack(spacing: 0) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.inkSecondary)
                    TextField("Where to?", text: $query)
                        .submitLabel(.search)
                        .onSubmit { nav.search(query) }
                    if nav.phase == .planning { ProgressView() }
                }
                .padding(14)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                .padding(12)
                if let error = nav.error {
                    Text(error).font(.footnote).foregroundStyle(Theme.danger).padding(.horizontal, 16)
                }
                PlaceList(query: query)
            }
            .frame(maxHeight: 320)
        case .preview:
            VStack(alignment: .leading, spacing: 12) {
                if let route = nav.route {
                    Text(nav.destination?.name ?? "").font(.headline).foregroundStyle(Theme.ink)
                    Text("\(Format.distance(route.distance)) · \(Format.duration(route.expectedTravelTime))")
                        .font(.subheadline).foregroundStyle(Theme.inkSecondary)
                }
                Button("Start") { nav.start() }.buttonStyle(PrimaryButtonStyle())
                Button("Cancel") { nav.stop() }
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .padding(16)
        case .navigating, .arrived:
            HStack {
                if let p = nav.progress, nav.phase == .navigating {
                    Text("\(Format.distance(p.remainingM)) left").font(.headline).foregroundStyle(Theme.ink)
                } else {
                    Text("You have arrived").font(.headline).foregroundStyle(Theme.ink)
                }
                Spacer()
                Button("Stop") { nav.stop() }
                    .font(.headline)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 24)
                    .frame(minHeight: 48)
                    .background(Theme.danger, in: Capsule())
            }
            .padding(16)
        }
    }
}

/// The next maneuver: arrow, distance, sentence.
private struct ManeuverBar: View {
    @EnvironmentObject private var nav: NavEngine

    var body: some View {
        HStack(spacing: 16) {
            TurnIcon(turn: nav.dashNav?.turn ?? KawaProtocol.turnNone, size: 64)
            VStack(alignment: .leading, spacing: 2) {
                Text(Format.distance(nav.progress?.distanceToNextM ?? 0))
                    .font(Theme.numbers(36)).foregroundStyle(Theme.accentText)
                Text(nav.progress?.next?.instruction ?? "")
                    .font(.subheadline).foregroundStyle(Theme.inkSecondary).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(Theme.sunken)
    }
}

/// Search results, or the places ridden to before while nothing is searched.
private struct PlaceList: View {
    @EnvironmentObject private var nav: NavEngine
    let query: String

    var body: some View {
        List {
            if nav.results.isEmpty || query.isEmpty {
                if !nav.recents.isEmpty {
                    Section("Recent") {
                        ForEach(nav.recents) { place in
                            row(place.name, place.detail) { nav.plan(to: place) }
                        }
                    }
                }
            } else {
                ForEach(nav.results, id: \.self) { item in
                    row(item.name ?? "", item.placemark.title ?? "") { nav.plan(to: item) }
                }
            }
        }
        .listStyle(.plain)
    }

    private func row(_ title: String, _ detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(Theme.ink)
                if !detail.isEmpty && detail != title {
                    Text(detail).font(.footnote).foregroundStyle(Theme.inkSecondary).lineLimit(1)
                }
            }
            .frame(minHeight: 44, alignment: .leading)
        }
    }
}

/// Asked once before anything goes to Apple: KawaNav sends nothing off the phone unless the rider
/// asks for it.
private struct ConsentView: View {
    @EnvironmentObject private var nav: NavEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Spacer()
            Image(systemName: "map").font(.system(size: 44)).foregroundStyle(Theme.accentText)
            Text("Routes come from Apple Maps").font(.title2.bold()).foregroundStyle(Theme.ink)
            Text("To search a place and plan a route, KawaNav sends your search, your position and the destination to Apple. Nothing else leaves the phone, and nothing is sent before you agree.")
                .foregroundStyle(Theme.inkSecondary)
            Spacer()
            Button("Agree and continue") { nav.consent = true }.buttonStyle(PrimaryButtonStyle())
        }
        .padding(24)
    }
}

extension Format {
    /// "58 min", "1 h 24".
    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h " + (minutes % 60 < 10 ? "0" : "") + "\(minutes % 60)"
    }
}
