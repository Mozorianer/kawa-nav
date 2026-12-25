import KawaNavCore
import MapKit
import SwiftUI

/// Navigation: the map over the whole screen, and what is needed right now floating on it. Search a
/// place, plan a round trip or open a route, see it, ride it. The next maneuver shows here, on the dash
/// and on CarPlay.
struct NavView: View {
    @EnvironmentObject private var nav: NavEngine

    var body: some View {
        if nav.consent { NavMap() } else { ConsentView() }
    }
}

private struct NavMap: View {
    @EnvironmentObject private var nav: NavEngine
    @State private var camera: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var importing = false
    @State private var roundTrip = UserDefaults.standard.bool(forKey: "roundTrip")
    @State private var editing: SavedRoute?

    var body: some View {
        Map(position: $camera) {
            UserAnnotation()
            if let route = nav.route {
                MapPolyline(route.polyline).stroke(.black.opacity(0.35), lineWidth: 9)
                MapPolyline(route.polyline).stroke(Theme.accentText, lineWidth: 6)
            }
            if case .known(let parts) = nav.surface, let line = nav.following?.line {
                ForEach(parts, id: \.from) { part in
                    MapPolyline(ShownRoute(line.piece(from: part.from, to: part.to), distance: 0, time: 0).polyline)
                        .stroke(Theme.warnFill, lineWidth: 6)
                }
            }
            if let place = nav.destination {
                Marker(place.name, systemImage: "flag.checkered", coordinate: place.coordinate).tint(Theme.accentText)
            }
        }
        .mapControls {
            MapUserLocationButton()
            MapCompass()
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if nav.phase == .navigating || nav.phase == .arrived { ManeuverCard().padding(.horizontal, 12).padding(.top, 4) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            panel.padding(.horizontal, 12).padding(.bottom, 10)
        }
        .animation(.snappy, value: nav.phase)
        .onChange(of: nav.route?.polyline) { _, line in
            // a new route while riding must not take the map away from the rider
            if let line, nav.phase != .navigating {
                let r = line.boundingMapRect
                camera = .rect(r.insetBy(dx: -r.width * 0.1 - 1000, dy: -r.height * 0.1 - 1000))
            }
        }
        .onChange(of: nav.phase) { _, phase in
            if phase == .navigating { camera = .userLocation(followsHeading: true, fallback: .automatic) }
            if phase == .idle { camera = .userLocation(fallback: .automatic) }
            keepScreenOn(phase == .navigating)
        }
        .onAppear {
            if UserDefaults.standard.bool(forKey: "editRoute") { editing = nav.routes.first } // for screenshots
            nav.watchPosition()
            keepScreenOn(nav.phase == .navigating)
        }
        .onDisappear {
            nav.unwatchPosition()
            keepScreenOn(false)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.gpx, .xml]) { result in
            if case .success(let url) = result { nav.importGpx(url) }
        }
        .sheet(isPresented: $roundTrip) { RoundTripView(nav: nav) }
        .fullScreenCover(item: $editing) { RouteEditor(route: $0) }
    }

    @ViewBuilder private var panel: some View {
        switch nav.phase {
        case .idle: StartPanel(importing: $importing, roundTrip: $roundTrip, editing: $editing)
        case .planning: PlanningPanel()
        case .preview: PreviewPanel(editing: $editing)
        case .navigating, .arrived: RidingPanel()
        }
    }

    /// The map stays visible on the handlebar while riding.
    private func keepScreenOn(_ on: Bool) {
        UIApplication.shared.isIdleTimerDisabled = on
    }
}

/// A panel floating on the map.
private struct Floating: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 16, y: 4)
    }
}

private struct ErrorLine: View {
    @EnvironmentObject private var nav: NavEngine

    var body: some View {
        if let error = nav.error {
            Label(error, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(Theme.danger)
        }
    }
}

// MARK: where to

/// Search, round trip, GPX; pulled up, the saved routes and the places ridden to before.
private struct StartPanel: View {
    @EnvironmentObject private var nav: NavEngine
    @Binding var importing: Bool
    @Binding var roundTrip: Bool
    @Binding var editing: SavedRoute?
    @State private var query = ""
    @State private var open = false
    @FocusState private var typing: Bool

    private var searching: Bool { !query.isEmpty && !nav.results.isEmpty }
    private var hasList: Bool { searching || !nav.routes.isEmpty || !nav.recents.isEmpty }

    var body: some View {
        VStack(spacing: 12) {
            if hasList {
                Button { withAnimation(.snappy) { open.toggle() } } label: {
                    Capsule().fill(Theme.inkSecondary.opacity(0.5)).frame(width: 40, height: 5)
                        .frame(maxWidth: .infinity, minHeight: 24).contentShape(Rectangle())
                }
                .accessibilityLabel(Text("Saved routes and recent places"))
                .padding(.bottom, -12)
            }
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.inkSecondary)
                TextField("Where to?", text: $query)
                    .submitLabel(.search)
                    .focused($typing)
                    .onSubmit { nav.search(query) }
                if !query.isEmpty {
                    Button {
                        query = ""
                        nav.search("")
                    } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.inkSecondary) }
                        .accessibilityLabel(Text("Clear"))
                }
            }
            .font(.title3)
            .padding(.horizontal, 16)
            .frame(minHeight: 52)
            .background(Theme.ink.opacity(0.08), in: Capsule())
            ErrorLine()
            if !searching && !typing {
                HStack(spacing: 10) {
                    tile("Round trip", "arrow.triangle.capsulepath") { roundTrip = true }
                    tile("Import GPX", "square.and.arrow.down") { importing = true }
                }
            }
            if hasList && (open || searching) {
                ScrollView { list }
                    .frame(maxHeight: typing ? 220 : 340)
                    .scrollBounceBehavior(.basedOnSize)
            }
        }
        .padding(14)
        .modifier(Floating())
        .gesture(DragGesture(minimumDistance: 15).onEnded { g in
            if abs(g.translation.height) > 25 { withAnimation(.snappy) { open = g.translation.height < 0 } }
        })
        .onChange(of: typing) { _, on in if on { open = true } }
    }

    private func tile(_ title: LocalizedStringKey, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink)
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(Theme.accent.opacity(0.22), in: Capsule())
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            if searching {
                ForEach(nav.results, id: \.self) { item in
                    row("mappin.and.ellipse", item.name ?? "", item.placemark.title ?? "") { nav.plan(to: item) }
                }
            } else {
                if !nav.routes.isEmpty { header("Routes") }
                ForEach(nav.routes) { route in
                    HStack(spacing: 0) {
                        row("point.topleft.down.to.point.bottomright.curvepath", route.name, Format.distance(route.line.length)) { nav.open(route) }
                        RouteMenu(nav: nav, route: route, saved: true, editing: $editing)
                    }
                }
                if !nav.recents.isEmpty { header("Recent") }
                ForEach(nav.recents) { place in
                    row("clock", place.name, place.detail) { nav.plan(to: place) }
                }
            }
        }
    }

    private func header(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.footnote.weight(.semibold)).foregroundStyle(Theme.inkSecondary).padding(.top, 8).padding(.leading, 4)
    }

    private func row(_ icon: String, _ title: String, _ detail: String, action: @escaping () -> Void) -> some View {
        Button {
            typing = false
            action()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).foregroundStyle(Theme.accentText).frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(Theme.ink).lineLimit(1)
                    if !detail.isEmpty && detail != title {
                        Text(detail).font(.footnote).foregroundStyle(Theme.inkSecondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// What can be done with a route: change it on the map, rename, turn round, share, delete.
struct RouteMenu: View {
    /// Not observed: an open menu must not be drawn anew.
    let nav: NavEngine
    let route: SavedRoute
    let saved: Bool
    @Binding var editing: SavedRoute?
    @State private var renaming = false
    @State private var deleting = false
    @State private var name = ""

    var body: some View {
        Menu {
            Button { editing = route } label: { Label("Change on the map", systemImage: "point.topleft.down.to.point.bottomright.curvepath") }
            Button {
                name = route.name
                renaming = true
            } label: { Label("Rename", systemImage: "pencil") }
            Button {
                var r = route
                r.line = route.line.reversed
                nav.change(r)
            } label: { Label("Ride it the other way round", systemImage: "arrow.left.arrow.right") }
            ShareLink(item: RouteFile(route: route), preview: SharePreview(route.name)) { Label("Share as GPX", systemImage: "square.and.arrow.up") }
            if saved {
                Button(role: .destructive) { deleting = true } label: { Label("Delete route", systemImage: "trash") }
            }
        } label: {
            Image(systemName: "ellipsis.circle").font(.title3).foregroundStyle(Theme.inkSecondary)
                .frame(width: 48, height: 48).contentShape(Rectangle())
        }
        .accessibilityLabel(Text("Change the route"))
        .alert("Rename", isPresented: $renaming) {
            TextField("Name", text: $name)
            Button("Save") { nav.rename(route, to: name) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete this route?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete route", role: .destructive) {
                if nav.following?.id == route.id { nav.stop() }
                nav.delete(route)
            }
        }
    }
}

// MARK: planning and preview

private struct PlanningPanel: View {
    @EnvironmentObject private var nav: NavEngine

    var body: some View {
        HStack(spacing: 14) {
            ProgressView()
            Text(nav.planningTrip ? "Looking for good roads…" : "Planning the route…").foregroundStyle(Theme.ink)
            Spacer(minLength: 0)
            Button("Cancel") { nav.stop() }.frame(minHeight: 48)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .modifier(Floating())
    }
}

private struct PreviewPanel: View {
    @EnvironmentObject private var nav: NavEngine
    @Binding var editing: SavedRoute?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(nav.destination?.name ?? "").font(.headline).foregroundStyle(Theme.ink).lineLimit(2)
                    if let route = nav.route {
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(Format.distance(route.distance)).font(Theme.numbers(30)).foregroundStyle(Theme.accentText)
                            Text(Format.duration(route.expectedTravelTime)).font(Theme.numbers(22)).foregroundStyle(Theme.ink)
                        }
                    }
                }
                Spacer(minLength: 0)
                if let route = nav.following { RouteMenu(nav: nav, route: route, saved: nav.isSaved(route), editing: $editing) }
                Button { nav.stop() } label: {
                    Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(Theme.inkSecondary)
                        .frame(width: 44, height: 48)
                }
                .accessibilityLabel(Text("Cancel"))
            }
            if let route = nav.following {
                if route.line.open.isEmpty {
                    Label("\(route.line.maneuvers.count) turns on the route", systemImage: "checkmark.circle")
                        .font(.subheadline).foregroundStyle(Theme.inkSecondary)
                } else {
                    ProgressView(value: route.line.checked) {
                        Text("Looking up the turns. You can start already.")
                            .font(.subheadline).foregroundStyle(Theme.inkSecondary)
                    }
                    .tint(Theme.accentText)
                    .animation(.default, value: route.line.checked)
                }
                SurfaceLine()
                if nav.trip == nil {
                    Toggle("Join at the nearest point", isOn: $nav.joinNearest).tint(Theme.accentText)
                } else {
                    HStack(spacing: 10) {
                        Button { nav.anotherTrip() } label: {
                            Label("Another one", systemImage: "shuffle").frame(maxWidth: .infinity, minHeight: 36)
                        }
                        Button { nav.saveShown() } label: {
                            Label(nav.isSaved(route) ? "Saved" : "Save", systemImage: nav.isSaved(route) ? "checkmark" : "bookmark")
                                .frame(maxWidth: .infinity, minHeight: 36)
                        }
                        .disabled(nav.isSaved(route))
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                }
            }
            ErrorLine()
            Button("Start") { nav.start() }.buttonStyle(PrimaryButtonStyle())
        }
        .padding(16)
        .modifier(Floating())
    }
}

/// Gravel on the route, when the rider asked for that check.
private struct SurfaceLine: View {
    @EnvironmentObject private var nav: NavEngine

    var body: some View {
        Group {
            switch nav.surface {
            case .checking: Label("Looking for gravel…", systemImage: "road.lanes").foregroundStyle(Theme.inkSecondary)
            case .failed: Label("The surface could not be checked.", systemImage: "questionmark.circle").foregroundStyle(Theme.inkSecondary)
            case .known(let parts) where parts.isEmpty:
                Label("No gravel known on this route", systemImage: "road.lanes").foregroundStyle(Theme.inkSecondary)
            case .known(let parts):
                Label("\(Format.distance(SurfaceCheck.metres(parts))) not paved, orange on the map", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.warn)
            case nil: EmptyView()
            }
        }
        .font(.subheadline)
    }
}

// MARK: riding

/// The next maneuver: arrow, distance, sentence.
private struct ManeuverCard: View {
    @EnvironmentObject private var nav: NavEngine

    var body: some View {
        HStack(spacing: 16) {
            TurnIcon(turn: nav.dashNav?.turn ?? KawaProtocol.turnNone, size: 72)
            VStack(alignment: .leading, spacing: 2) {
                Text(Format.distance(nav.progress?.distanceToNextM ?? 0))
                    .font(Theme.numbers(44)).foregroundStyle(Theme.accentText)
                Text(nav.progress?.next?.text ?? "")
                    .font(.headline).foregroundStyle(Theme.ink).lineLimit(2).minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .shadow(color: .black.opacity(0.25), radius: 16, y: 4)
        .accessibilityElement(children: .combine)
    }
}

/// When the rider is there, how long and how far it still is.
private struct RidingPanel: View {
    @EnvironmentObject private var nav: NavEngine

    var body: some View {
        HStack(spacing: 18) {
            if let p = nav.progress, nav.phase == .navigating {
                let seconds = nav.route.map { $0.expectedTravelTime * p.remainingM / max(1, $0.distance) } ?? 0
                value(Date(timeIntervalSinceNow: seconds).formatted(date: .omitted, time: .shortened), "Arrival")
                value(Format.duration(seconds), "Time")
                value(Format.distance(p.remainingM), "Distance")
            } else {
                Text("You have arrived").font(.headline).foregroundStyle(Theme.ink)
            }
            Spacer(minLength: 0)
            Button { nav.stop() } label: {
                Image(systemName: "xmark").font(.title3.bold()).foregroundStyle(.white)
                    .frame(width: 56, height: 56).background(Theme.danger, in: Circle())
            }
            .accessibilityLabel(Text("Stop"))
        }
        .padding(.leading, 20)
        .padding([.vertical, .trailing], 12)
        .modifier(Floating())
    }

    private func value(_ text: String, _ label: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(text).font(Theme.numbers(22)).foregroundStyle(Theme.ink).lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.caption).foregroundStyle(Theme.inkSecondary).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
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
            Text("To search a place and plan a route, KawaNav sends your search, your position, the destination, the corners of a round trip and the roads of an imported route to Apple. Nothing else leaves the phone, and nothing is sent before you agree.")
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
