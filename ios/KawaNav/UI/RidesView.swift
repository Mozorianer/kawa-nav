import KawaNavCore
import MapKit
import SwiftUI

/// The recorded rides, and the one going on.
struct RidesView: View {
    @EnvironmentObject private var recorder: RideRecorder
    /// `-ride YES` opens the newest ride (the screenshots in CI use it).
    @State private var path = NavigationPath()

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section { RecordingCard() }
                if recorder.needsAlways {
                    Section {
                        Label("Rides without a track", systemImage: "location.slash").font(.headline).foregroundStyle(Theme.warn)
                        Text("With the phone in your pocket, iOS gives KawaNav the position only when location access is set to Always. It is used for your rides and stays on the phone.")
                            .font(.subheadline).foregroundStyle(Theme.inkSecondary)
                        Button("Allow Always") { recorder.askForAlways() }
                    }
                }
                Section {
                    ForEach(recorder.rides) { ride in
                        NavigationLink(value: ride.id) { row(ride) }
                    }
                    .onDelete { rows in rows.map { recorder.rides[$0] }.forEach(recorder.delete) }
                } footer: {
                    if recorder.rides.isEmpty {
                        Text("No rides yet. They stay on the phone only.")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle("Rides")
            .navigationDestination(for: String.self) { id in
                if let ride = recorder.rides.first(where: { $0.id == id }) { RideView(ride: ride) }
            }
            .onAppear {
                if UserDefaults.standard.bool(forKey: "ride"), path.isEmpty, let first = recorder.rides.first {
                    path.append(first.id)
                }
            }
        }
    }

    private func row(_ ride: RideSummary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(RideView.title(ride)).font(.headline).foregroundStyle(Theme.ink)
            HStack(spacing: 12) {
                Text(Format.distance(ride.distanceM)).font(Theme.numbers(20)).foregroundStyle(Theme.accentText)
                Text(Format.duration(ride.activeS)).font(.subheadline).foregroundStyle(Theme.inkSecondary)
                if let v = ride.maxKmh {
                    Text("max. \(Int(v.rounded())) km/h").font(.subheadline).foregroundStyle(Theme.inkSecondary)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

/// What the recorder does now, with its one button. On the Rides and the Home screen.
struct RecordingCard: View {
    @EnvironmentObject private var recorder: RideRecorder

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Label(title, systemImage: recorder.state == .waiting ? "pause.circle.fill" : "record.circle")
                    .font(.headline)
                    .foregroundStyle(recorder.state == .recording ? Theme.danger : Theme.ink)
                Spacer(minLength: 0)
                Button(recorder.state == .idle ? "Record" : "End") {
                    if recorder.state == .idle { recorder.start() } else { recorder.stop() }
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
            }
            if let ride = recorder.current {
                Text("\(Format.distance(ride.distanceM)) · \(Format.duration(ride.activeS))")
                    .font(Theme.numbers(24)).foregroundStyle(Theme.accentText)
            }
            if let hint { Text(hint).font(.subheadline).foregroundStyle(Theme.inkSecondary) }
        }
    }

    private var title: LocalizedStringKey {
        switch recorder.state {
        case .idle: return recorder.auto ? "Records by itself" : "Not recording"
        case .recording: return "Recording your ride"
        case .waiting: return "Ride paused"
        }
    }

    private var hint: LocalizedStringKey? {
        switch recorder.state {
        case .idle: return recorder.auto ? "A ride starts when you ride off and ends after the ignition is off." : nil
        case .recording: return nil
        case .waiting: return "Goes on when the bike is switched on again."
        }
    }
}

/// One ride: its track, its numbers, and the way to share or delete it.
struct RideView: View {
    let ride: RideSummary
    @EnvironmentObject private var recorder: RideRecorder
    @EnvironmentObject private var nav: NavEngine
    @EnvironmentObject private var maps: OfflineMaps
    @Environment(\.dismiss) private var dismiss
    @StateObject private var control = MapControl()
    @State private var track: [[CLLocationCoordinate2D]] = []
    @State private var gpx: URL?
    @State private var deleting = false

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    static func title(_ ride: RideSummary) -> String {
        Date(timeIntervalSince1970: ride.start).formatted(.dateTime.weekday(.wide).day().month(.wide).hour().minute())
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                if ride.hasTrack {
                    trackView
                        .frame(height: 300)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                }
                Card {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                        Stat(value: (ride.distanceM / 1000).formatted(.number.precision(.fractionLength(1))), unit: "km", label: "Distance")
                        Stat(value: Format.duration(ride.activeS), unit: "", label: "Riding time")
                        Stat(value: whole(ride.averageKmh), unit: "km/h", label: "Average")
                        Stat(value: whole(ride.maxKmh), unit: "km/h", label: "Top speed")
                        Stat(value: whole(ride.maxLeanLeft), unit: "°", label: "Lean left")
                        Stat(value: whole(ride.maxLeanRight), unit: "°", label: "Lean right")
                        Stat(value: ride.maxRpm.map(Format.number) ?? "–", unit: String(localized: "rpm"), label: "Engine speed, highest")
                    }
                }
                if let gpx {
                    ShareLink(item: gpx) { Label("Share as GPX", systemImage: "square.and.arrow.up") }
                        .buttonStyle(PrimaryButtonStyle())
                }
                Button("Delete ride", role: .destructive) { deleting = true }.frame(minHeight: 48)
            }
            .padding(16)
        }
        .background(Theme.bg)
        .navigationTitle(RideView.title(ride))
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Delete this ride?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete ride", role: .destructive) {
                dismiss()
                recorder.delete(ride)
            }
        }
        .task { await load() }
    }

    /// On the offline map, or on Apple's if the rider agreed to it (loading it tells Apple where the ride was), else the bare line.
    @ViewBuilder private var trackView: some View {
        if nav.consent || !maps.sheets.isEmpty {
            KawaMap(control: control, contents: MapContents(lines: track.indices.map { i in
                .init(key: "track \(i) \(track[i].count)", polyline: MKPolyline(coordinates: track[i], count: track[i].count), width: 5)
            }), showsRider: false)
            .onChange(of: track.count, initial: true) {
                let all = track.map { MKPolyline(coordinates: $0, count: $0.count).boundingMapRect }
                if let first = all.first { control.show(all.dropFirst().reduce(first) { $0.union($1) }, animated: false) }
            }
        } else {
            Canvas { context, size in
                let all = track.joined()
                guard let south = all.map(\.latitude).min(), let north = all.map(\.latitude).max(),
                      let west = all.map(\.longitude).min(), let east = all.map(\.longitude).max() else { return }
                let squeeze = cos((south + north) / 2 * .pi / 180)
                let w = max((east - west) * squeeze, 1e-6), h = max(north - south, 1e-6)
                let scale = min((size.width - 40) / w, (size.height - 40) / h)
                for part in track {
                    var line = Path()
                    line.addLines(part.map {
                        CGPoint(x: size.width / 2 + (($0.longitude - (west + east) / 2) * squeeze) * scale,
                                y: size.height / 2 - ($0.latitude - (south + north) / 2) * scale)
                    })
                    context.stroke(line, with: .color(Theme.accentText), style: .init(lineWidth: 4, lineCap: .round, lineJoin: .round))
                }
            }
            .background(Theme.surface)
        }
    }

    private func whole(_ v: Double?) -> String {
        v.map { String(Int($0.rounded())) } ?? "–"
    }

    private func load() async {
        let samples = await recorder.samples(ride)
        let every = max(1, samples.count / 2000)
        var parts: [[CLLocationCoordinate2D]] = [[]]
        var last: Double?
        for (i, s) in samples.enumerated() {
            guard let p = s.position else { continue }
            if let last, s.time - last > 60 { parts.append([]) } // a stop with the ignition off
            else if last != nil, i % every != 0 { continue }
            last = s.time
            parts[parts.count - 1].append(.init(latitude: p.latitude, longitude: p.longitude))
        }
        track = parts.filter { $0.count > 1 }
        guard ride.hasTrack else { return }
        let url = URL.temporaryDirectory.appending(path: "Ride_\(ride.id).gpx")
        if (try? RideGpx.write(samples, name: RideView.title(ride)).write(to: url, atomically: true, encoding: .utf8)) != nil {
            gpx = url
        }
    }
}
