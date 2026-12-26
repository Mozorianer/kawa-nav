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
    @State private var showMaps = BikeSession.demo && UserDefaults.standard.string(forKey: "demoMaps") != nil
    @State private var showFuel = false

    /// When the rider moved the map by hand: it comes back a little later.
    @State private var movedByHand: Date?

    private var riding: Bool { nav.phase == .navigating || nav.phase == .free }

    var body: some View {
        Map(position: $camera) {
            UserAnnotation()
            if let route = nav.route {
                MapPolyline(route.polyline).stroke(.black.opacity(0.35), lineWidth: 9)
                MapPolyline(route.polyline).stroke(Theme.accentText, lineWidth: 6)
            }
            if nav.phase != .free, let marks { roadMarks(marks) }
            ForEach(nav.following?.stops ?? []) { Marker($0.name, systemImage: "mappin", coordinate: $0.coordinate).tint(.orange) }
            if let place = nav.destination {
                Marker(place.name, systemImage: "flag.checkered", coordinate: place.coordinate).tint(Theme.accentText)
            }
        }
        .mapControls {
            MapUserLocationButton()
            MapCompass()
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 8) {
                if nav.phase == .navigating || nav.phase == .arrived { ManeuverCard() }
                if riding, let notice = nav.notice { NoticeCard(notice: notice) }
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)
            .animation(.snappy, value: nav.notice?.what)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                if riding { SpeedBadge() }
                panel
            }
            .padding(.horizontal, 12).padding(.bottom, 10)
        }
        .animation(.snappy, value: nav.phase)
        .onChange(of: camera.positionedByUser) { _, byHand in if byHand { movedByHand = Date() } }
        .onReceive(nav.fixes) { fix in
            guard riding else { return }
            if let t = movedByHand, Date().timeIntervalSince(t) < 12 { return }
            movedByHand = nil
            withAnimation(.linear(duration: 1)) { follow(fix) }
        }
        .onChange(of: nav.route?.polyline) { _, line in
            // a new route while riding must not take the map away from the rider
            if let line, nav.phase != .navigating {
                let r = line.boundingMapRect
                camera = .rect(r.insetBy(dx: -r.width * 0.1 - 1000, dy: -r.height * 0.1 - 1000))
            }
        }
        .onChange(of: nav.phase) { _, phase in
            if riding { movedByHand = nil }
            if riding, let fix = nav.location { follow(fix) }
            if phase == .idle { camera = .userLocation(fallback: .automatic) }
            keepScreenOn(riding)
        }
        .onAppear {
            if UserDefaults.standard.bool(forKey: "editRoute") { editing = nav.routes.first } // for screenshots
            nav.watchPosition()
            keepScreenOn(riding)
        }
        .onDisappear {
            nav.unwatchPosition()
            keepScreenOn(false)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.gpx, .xml]) { result in
            if case .success(let url) = result { nav.importGpx(url) }
        }
        .sheet(isPresented: $roundTrip) { RoundTripView(nav: nav) }
        .onReceive(nav.$shared) { if $0 != nil { roundTrip = true } }
        .sheet(isPresented: $showMaps) { NavigationStack { OfflineMapsView().toolbar { Button("Done") { showMaps = false } } } }
        .sheet(isPresented: $showFuel) { FuelSheet(nav: nav) }
        .fullScreenCover(item: $editing) { RouteEditor(route: $0) }
    }

    private func follow(_ fix: CLLocation) {
        let v = nav.view(at: fix)
        camera = .camera(MapCamera(centerCoordinate: v.center, distance: v.metres, heading: v.heading, pitch: v.pitch))
    }

    private struct Marks {
        let rough: [(spot: RoadReport.Spot, path: [Coordinate])]
        let spots: [(spot: RoadReport.Spot, at: CLLocationCoordinate2D)]
        let fuel: [RoadReport.Fuel]
    }

    /// What waits on the way, for the map: not more than can be told apart.
    private var marks: Marks? {
        guard let r = nav.report else { return nil }
        var spots: [(spot: RoadReport.Spot, at: CLLocationCoordinate2D)] = []
        for s in r.points(of: r.spots) {
            guard let c = s.path.first, spots.count < 60 else { continue }
            spots.append((spot: s.spot, at: CLLocationCoordinate2D(latitude: c.latitude, longitude: c.longitude)))
        }
        return Marks(rough: r.points(of: r.unpaved), spots: spots, fuel: Array(r.fuel.prefix(40)))
    }

    @MapContentBuilder
    private func roadMarks(_ marks: Marks) -> some MapContent {
        ForEach(marks.rough, id: \.spot.from) { MapPolyline(ShownRoute($0.path, distance: 0, time: 0).polyline).stroke(Theme.warnFill, lineWidth: 6) }
        ForEach(marks.spots, id: \.spot.from) { m in
            Annotation(Sentences.hazard(m.spot.kind), coordinate: m.at) {
                Image(systemName: Sentences.symbol(m.spot.kind)).font(.caption.bold()).foregroundStyle(.black)
                    .frame(width: 26, height: 26).background(Theme.warnFill, in: Circle()).overlay(Circle().stroke(.white, lineWidth: 1.5))
            }
            .annotationTitles(.hidden)
        }
        ForEach(marks.fuel, id: \.at) { f in
            Annotation(f.name, coordinate: .init(latitude: f.position.latitude, longitude: f.position.longitude)) {
                Image(systemName: "fuelpump.fill").font(.caption2.bold()).foregroundStyle(.white)
                    .frame(width: 22, height: 22).background(.blue, in: Circle()).overlay(Circle().stroke(.white, lineWidth: 1))
            }
            .annotationTitles(.hidden)
        }
    }

    @ViewBuilder private var panel: some View {
        switch nav.phase {
        case .idle: StartPanel(importing: $importing, roundTrip: $roundTrip, editing: $editing, showMaps: $showMaps)
        case .planning: PlanningPanel()
        case .preview: PreviewPanel(editing: $editing)
        case .navigating, .arrived, .free: RidingPanel(showFuel: $showFuel)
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
    @EnvironmentObject private var maps: OfflineMaps
    @Binding var importing: Bool
    @Binding var roundTrip: Bool
    @Binding var editing: SavedRoute?
    @Binding var showMaps: Bool
    @State private var query = ""
    @State private var open = false
    @State private var choosing = false
    /// A short link that waits for the rider's yes.
    @State private var link: String?
    @AppStorage(NavEngine.googleKey) private var mayOpen = false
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
                    .onSubmit {
                        guard let link = GoogleRoute.link(in: query) else { return nav.search(query) }
                        query = ""
                        read(link)
                    }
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
                    tile("Just ride", "speedometer") { if maps.graph == nil { showMaps = true } else { nav.rideFree() } }
                }
                HStack(spacing: 10) {
                    tile("Import", "square.and.arrow.down") { choosing = true }
                    tile("Offline maps", maps.graph == nil ? "arrow.down.circle" : "checkmark.circle") { showMaps = true }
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
        .onReceive(nav.$sharedLink.compactMap { $0 }.receive(on: DispatchQueue.main)) { link in
            guard nav.sharedLink != nil else { return }
            nav.sharedLink = nil
            read(link)
        }
        .confirmationDialog("Import a route", isPresented: $choosing, titleVisibility: .visible) {
            Button("GPX file") { importing = true }
            Button("Copied Google Maps link") { read(UIPasteboard.general.string ?? "") }
        } message: {
            Text("In Google Maps: Share, then Copy. A link holds the places only, so KawaNav plans the way between them.")
        }
        .alert("Open the link at Google?", isPresented: Binding(get: { link != nil }, set: { if !$0 { link = nil } }), presenting: link) { link in
            Button("Open") {
                mayOpen = true
                nav.openGoogle(link)
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("A short link does not say where it leads. KawaNav asks Google once for each link you import and sends nothing else.")
        }
    }

    /// A short link is only opened at Google when the rider agreed to it.
    private func read(_ text: String) {
        if !mayOpen, let short = GoogleRoute.link(in: text), GoogleRoute.isShort(short) { link = short } else { nav.openGoogle(text) }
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
            if let link = GoogleRoute.link(line: route.line.path) {
                ShareLink(item: link) { Label("Share as Google Maps link", systemImage: "link") }
            }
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
                if let trip = nav.trip, trip.end == nil, !trip.vias.isEmpty, route.line.length > trip.lengthM * 1.15 {
                    Label("Your stops need more than the \(Format.distance(trip.lengthM)) you wished for.", systemImage: "info.circle")
                        .font(.subheadline).foregroundStyle(Theme.inkSecondary)
                }
                if nav.trip == nil {
                    Toggle("Join at the nearest point", isOn: $nav.joinNearest).tint(Theme.accentText)
                } else {
                    HStack(spacing: 10) {
                        if nav.trip?.varies == true {
                            Button { nav.anotherTrip() } label: {
                                Label(nav.trip?.end == nil ? "Another round trip" : "Another route", systemImage: "shuffle").frame(maxWidth: .infinity, minHeight: 36)
                            }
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
            if nav.following == nil && nav.isOffline {
                Picker("Roads", selection: $nav.style) {
                    Text("Quick").tag(RouteProfile.Kind.fastest)
                    Text("Winding").tag(RouteProfile.Kind.curvy)
                    Text("Very winding").tag(RouteProfile.Kind.extraCurvy)
                }
                .pickerStyle(.segmented)
                .onChange(of: nav.style) { nav.planAgain() }
            }
            RoadSummary()
            ErrorLine()
            Button("Start") { nav.start() }.buttonStyle(PrimaryButtonStyle())
        }
        .padding(16)
        .modifier(Floating())
    }
}

/// What waits on the route: bends, hazards, gravel, where to fill up.
private struct RoadSummary: View {
    @EnvironmentObject private var nav: NavEngine
    @EnvironmentObject private var bike: BikeSession

    var body: some View {
        if let r = nav.report {
            VStack(alignment: .leading, spacing: 6) {
                let sharp = r.bends.filter { $0.severity == 2 }.count, hairpins = r.bends.filter { $0.severity == 3 }.count
                if sharp + hairpins > 0 {
                    Label {
                        Text(verbatim: [hairpins > 0 ? String(localized: "\(hairpins) hairpins") : nil, sharp > 0 ? String(localized: "\(sharp) sharp bends") : nil]
                            .compactMap { $0 }.joined(separator: ", "))
                    } icon: { Image(systemName: "arrow.triangle.turn.up.right.diamond") }
                        .foregroundStyle(Theme.inkSecondary)
                }
                if r.known > 0.5 {
                    let rough = r.unpaved.reduce(0) { $0 + $1.length }
                    if rough > 0 {
                        Label("\(Format.distance(rough)) not paved, orange on the map", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warn)
                    } else {
                        Label("No gravel known on this route", systemImage: "road.lanes").foregroundStyle(Theme.inkSecondary)
                    }
                    let kinds = Hazard.Kind.allCases.filter { k in k != .unpaved && k != .badRoad && r.spots.contains { $0.kind == k } }
                    if !kinds.isEmpty {
                        Label {
                            Text(verbatim: kinds.map { k in
                                let of = r.spots.filter { $0.kind == k }
                                let metres = k == .cobbles ? " (\(Format.distance(of.reduce(0) { $0 + $1.length })))" : ""
                                return "\(Sentences.hazard(k)) \(of.count)×\(metres)"
                            }.joined(separator: ", "))
                        } icon: { Image(systemName: "exclamationmark.triangle") }
                            .foregroundStyle(Theme.inkSecondary)
                    }
                }
                if let fuel = nav.fuelAdvice(rangeKm: bike.snapshot.rangeKm) {
                    if let stop = fuel.stop, !fuel.missing {
                        Label("Fill up at \(stop.name.isEmpty ? String(localized: "Petrol station") : stop.name), after \(Format.distance(stop.at))", systemImage: "fuelpump.fill")
                            .foregroundStyle(Theme.warn)
                    } else {
                        Label("Your tank does not reach a petrol station on this route: fill up first.", systemImage: "fuelpump.fill").foregroundStyle(Theme.danger)
                    }
                }
            }
            .font(.subheadline)
            .lineLimit(2)
        }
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

/// The next bend or hazard: a symbol to take in at a glance, red when it comes too fast.
private struct NoticeCard: View {
    let notice: RoadAlerts.Notice

    private var tooFast: Bool {
        if case .bend(_, tooFast: true) = notice.what { return true }
        return false
    }

    var body: some View {
        HStack(spacing: 16) {
            switch notice.what {
            case .bend(let b, _):
                Image(uiImage: TurnArt.image(turn: b.turn, size: 56, color: tooFast ? .white : .black))
            case .spot(let s):
                Image(systemName: Sentences.symbol(s.kind)).font(.system(size: 36, weight: .bold)).frame(width: 56, height: 56)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: Sentences.what(notice)).font(.title3.bold()).lineLimit(2).minimumScaleFactor(0.8)
                if tooFast { Text("Slow down").font(.headline) }
            }
            Spacer(minLength: 0)
            if notice.distance > 0 {
                Text(Format.distance(Double(DashArbiter.roundDistance(notice.distance)))).font(Theme.numbers(30))
            }
        }
        .foregroundStyle(tooFast ? .white : .black)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(tooFast ? Color(uiColor: UIColor(rgb: 0xC62828)) : Theme.warnFill, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
        .accessibilityElement(children: .combine)
    }
}

/// The speed, and the limit as on the sign.
private struct SpeedBadge: View {
    @EnvironmentObject private var nav: NavEngine

    var body: some View {
        if let speed = nav.speedKmh {
            HStack(spacing: 10) {
                VStack(spacing: -4) {
                    Text(verbatim: "\(speed)").font(Theme.numbers(38))
                        .foregroundStyle(nav.limit.map { speed > $0 + 5 } == true ? Theme.danger : Theme.ink)
                    Text(verbatim: "km/h").font(.caption).foregroundStyle(Theme.inkSecondary)
                }
                .frame(minWidth: 64)
                if let limit = nav.limit {
                    Text(verbatim: "\(limit)").font(Theme.numbers(24)).foregroundStyle(.black)
                        .frame(width: 56, height: 56)
                        .background(.white, in: Circle())
                        .overlay(Circle().strokeBorder(Color(uiColor: UIColor(rgb: 0xC8102E)), lineWidth: 6))
                        .accessibilityLabel(Text("Speed limit \(limit)"))
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .modifier(Floating())
        }
    }
}

/// Petrol stations around: a tap leads there, and back to the route after it.
private struct FuelSheet: View {
    /// Not observed: the list must not be drawn anew each second.
    let nav: NavEngine
    @Environment(\.dismiss) private var dismiss
    @State private var stations: [NavEngine.Station]?

    var body: some View {
        NavigationStack {
            Group {
                if let stations, !stations.isEmpty {
                    List(stations) { s in
                        Button {
                            nav.detour(to: s.place)
                            dismiss()
                        } label: {
                            HStack {
                                Image(systemName: "fuelpump.fill").foregroundStyle(Theme.accentText)
                                Text(s.place.name).font(.title3).foregroundStyle(Theme.ink).lineLimit(1)
                                Spacer()
                                Text(Format.distance(s.metres)).font(Theme.numbers(22)).foregroundStyle(Theme.accentText)
                            }
                            .frame(minHeight: 56)
                        }
                    }
                } else if stations != nil {
                    ContentUnavailableView("None found", systemImage: "fuelpump")
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("Petrol stations nearby")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .task { stations = await nav.stations() }
    }
}

/// When the rider is there, how long and how far it still is.
private struct RidingPanel: View {
    @EnvironmentObject private var nav: NavEngine
    @EnvironmentObject private var bike: BikeSession
    @Binding var showFuel: Bool

    var body: some View {
        HStack(spacing: 14) {
            if nav.phase == .free {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Just ride").font(.headline).foregroundStyle(Theme.ink)
                    if let range = bike.snapshot.rangeKm {
                        Text("Range \(range) km").font(.subheadline).foregroundStyle(Theme.inkSecondary)
                    }
                }
            } else if let p = nav.progress, nav.phase == .navigating {
                let seconds = nav.route.map { $0.expectedTravelTime * p.remainingM / max(1, $0.distance) } ?? 0
                value(Date(timeIntervalSinceNow: seconds).formatted(date: .omitted, time: .shortened), "Arrival")
                value(Format.duration(seconds), "Time")
                value(Format.distance(p.remainingM), "Distance")
            } else {
                Text("You have arrived").font(.headline).foregroundStyle(Theme.ink)
            }
            Spacer(minLength: 0)
            if nav.phase != .arrived {
                Button { showFuel = true } label: {
                    Image(systemName: "fuelpump.fill").font(.title3.bold()).foregroundStyle(bike.snapshot.lowFuel == true ? .black : Theme.ink)
                        .frame(width: 56, height: 56)
                        .background(bike.snapshot.lowFuel == true ? Theme.warnFill : Theme.ink.opacity(0.1), in: Circle())
                }
                .accessibilityLabel(Text("Petrol stations nearby"))
            }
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
            Text("To search a place and plan a route, KawaNav sends your search, your position, the destination, the corners of a round trip and the roads of an imported route to Apple. With an offline map, routes are worked out on the phone and only searches and the map view go to Apple. Nothing is sent before you agree.")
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
