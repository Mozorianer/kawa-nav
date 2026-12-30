import KawaNavCore
import MapKit
import SwiftUI

/// Navigation: the map over the whole screen, and what is needed right now floating on it. Search a
/// place, plan a round trip or open a route, see it, ride it. The next maneuver shows here, on the dash
/// and on CarPlay.
struct NavView: View {
    @EnvironmentObject private var nav: NavEngine
    @EnvironmentObject private var maps: OfflineMaps

    var body: some View {
        if nav.consent || maps.graph != nil { NavMap() } else { ConsentView() }
    }
}

private struct NavMap: View {
    @EnvironmentObject private var nav: NavEngine
    @StateObject private var control = MapControl()
    @State private var importing = false
    @State private var roundTrip = UserDefaults.standard.bool(forKey: "roundTrip")
    @State private var editing: SavedRoute?
    @State private var showMaps = BikeSession.demo && UserDefaults.standard.string(forKey: "demoMaps") != nil
    @State private var showNearby = BikeSession.demo && UserDefaults.standard.bool(forKey: "nearby")
    @State private var showHome = false
    @State private var nearKind = MapPlace.Kind.fuel
    /// What was found around, on the map and in the list; nil while it is looked for.
    @State private var near: [NavEngine.Station]?
    @State private var chosen: NavEngine.Station?
    /// A place taken from the map, to be asked about.
    @State private var picked: SavedPlace?

    /// When the rider moved the map by hand: it comes back a little later.
    @State private var movedByHand: Date?

    private var riding: Bool { nav.phase == .navigating || nav.phase == .free }
    private var asking: Bool { nav.phase == .idle || nav.phase == .preview }

    var body: some View {
        // the map goes on below the cards; what it shows stays between them
        GeometryReader { g in
            KawaMap(control: control, contents: contents, covered: g.safeAreaInsets,
                    pressed: { at in if asking && !showNearby { Task { picked = await nav.place(at: at) } } },
                    chosePlace: { p in if asking && !showNearby { picked = SavedPlace(p) } },
                    movedByHand: { movedByHand = Date() })
                .ignoresSafeArea()
        }
        .overlay(alignment: .trailing) {
            if !riding || movedByHand != nil {
                Button {
                    movedByHand = nil
                    if riding, let fix = nav.location { control.ride(nav.view(at: fix)) } else { control.showRider() }
                } label: {
                    Image(systemName: "location.fill").font(.headline).foregroundStyle(Theme.accentText)
                        .frame(width: 48, height: 48).background(.regularMaterial, in: Circle())
                }
                .accessibilityLabel(Text("Show my position"))
                .padding(.trailing, 12)
            }
        }
        .confirmationDialog(picked?.name ?? "", isPresented: Binding(get: { picked != nil }, set: { if !$0 { picked = nil } }),
                            titleVisibility: .visible, presenting: picked) { place in
            Button("Route there") { nav.plan(to: place) }
            Button("Trip starting there") {
                nav.lastPlaces.start = place
                roundTrip = true
            }
            Button("Set as home") { nav.home = place }
        } message: { place in
            if !place.detail.isEmpty { Text(verbatim: place.detail) }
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
                HStack(alignment: .bottom) {
                    if riding { SpeedBadge() }
                    Spacer(minLength: 0)
                    MapCredit()
                }
                panel
            }
            .padding(.horizontal, 12).padding(.bottom, 10)
        }
        .animation(.snappy, value: nav.phase)
        .onReceive(nav.fixes) { fix in
            guard riding, !showNearby else { return }
            if let t = movedByHand, Date().timeIntervalSince(t) < 12 { return }
            if movedByHand != nil { movedByHand = nil }
            control.ride(nav.view(at: fix))
        }
        .onChange(of: nav.route?.polyline) { _, line in
            // a new route while riding must not take the map away from the rider
            if let line, nav.phase != .navigating { control.show(line.boundingMapRect) }
        }
        .onChange(of: nav.phase) { _, phase in
            showNearby = false
            if riding { movedByHand = nil }
            if riding, let fix = nav.location { control.ride(nav.view(at: fix)) }
            if phase == .idle { control.showRider() }
            keepScreenOn(riding)
        }
        .onAppear {
            if UserDefaults.standard.bool(forKey: "editRoute") { editing = nav.routes.first } // for screenshots
            nav.watchPosition()
            if let line = nav.route?.polyline, !riding { control.show(line.boundingMapRect, animated: false) } else { control.showRider(animated: false) }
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
        .task(id: showNearby ? nearKind : nil) {
            near = nil
            chosen = nil
            guard showNearby else { return }
            let found = await nav.around(nearKind)
            guard !Task.isCancelled else { return }
            near = found
            see(Array(found.prefix(8)))
        }
        .onChange(of: showNearby) { _, on in if !on && nav.phase == .idle { control.showRider() } }
        .sheet(isPresented: $showHome) { HomeSheet(nav: nav) }
        .fullScreenCover(item: $editing) { RouteEditor(route: $0) }
    }

    /// The rider and these places, all on the map.
    private func see(_ stations: [NavEngine.Station]) {
        guard !stations.isEmpty else { return }
        let points = (stations.map(\.place.coordinate) + [nav.location?.coordinate].compactMap { $0 }).map(MKMapPoint.init)
        let all = points.reduce(MKMapRect.null) { $0.union(MKMapRect(origin: $1, size: .init(width: 1, height: 1))) }
        // a single one next to the rider: not closer than the streets around
        let least = 1500 * MKMapPointsPerMeterAtLatitude(stations[0].place.coordinate.latitude)
        control.show(all.insetBy(dx: min(0, (all.width - least) / 2), dy: min(0, (all.height - least) / 2)))
    }

    /// The route and what waits on it: not more than can be told apart.
    private var contents: MapContents {
        var c = MapContents()
        func at(_ p: Coordinate) -> CLLocationCoordinate2D { .init(latitude: p.latitude, longitude: p.longitude) }
        let warn = UIColor(rgb: 0xFB8C00)
        if let line = nav.route?.polyline {
            c.lines.append(.init(key: "route \(ObjectIdentifier(line).hashValue)", polyline: line, width: 7))
        }
        if nav.phase != .free, let r = nav.report {
            let id = "\(r.path.count) \(r.path.first?.latitude ?? 0) \(r.path.last?.longitude ?? 0)"
            for s in r.points(of: r.unpaved) where s.path.count > 1 {
                c.lines.append(.init(key: "rough \(s.spot.from) \(id)", polyline: ShownRoute(s.path, distance: 0, time: 0).polyline, colour: warn, width: 6, edged: false))
            }
            for s in r.points(of: r.spots).prefix(60) {
                guard let p = s.path.first else { continue }
                c.marks.append(.init(key: "spot \(s.spot.from)", at: at(p), image: MapArt.dot(Sentences.symbol(s.spot.kind), size: 26, fill: warn, ink: .black),
                                     label: Sentences.hazard(s.spot.kind)))
            }
            for f in r.fuel.prefix(40) {
                c.marks.append(.init(key: "fuel \(f.at)", at: at(f.position), image: MapArt.dot("fuelpump.fill", size: 24, fill: UIColor(rgb: 0x1F6FD1), ink: .white), label: f.name))
            }
        }
        // where the next limit begins
        if riding, let next = nav.limitAhead, let along = nav.roadAlong, let r = nav.report {
            c.marks.append(.init(key: "limit", at: at(r.point(at: along + next.distance)), image: MapArt.limit(next.kmh, size: 34), label: String(localized: "Speed limit \(next.kmh)")))
        }
        for s in nav.following?.stops ?? [] {
            c.marks.append(.init(key: "stop \(s.name)", at: s.coordinate, image: MapArt.dot("mappin", size: 30, fill: warn, ink: .black), label: s.name))
        }
        if showNearby {
            for s in near ?? [] {
                let on = s == chosen
                c.marks.append(.init(key: "near \(s.id)", at: s.place.coordinate,
                                     image: MapArt.dot(PlaceKinds.symbol(nearKind), size: on ? 46 : 32, fill: on ? UIColor(rgb: 0x80EE2D) : PlaceKinds.colour(nearKind), ink: on ? .black : .white),
                                     label: s.place.name) { withAnimation(.snappy) { chosen = s } })
            }
        }
        if let place = nav.destination {
            c.marks.append(.init(key: "goal", at: place.coordinate, image: MapArt.dot("flag.checkered", size: 34, fill: UIColor(rgb: 0x111111), ink: UIColor(rgb: 0x80EE2D)), label: place.name))
        }
        return c
    }

    @ViewBuilder private var panel: some View {
        if showNearby {
            NearbyPanel(kind: $nearKind, found: near, chosen: $chosen, see: { see([$0]) }, close: { showNearby = false })
        } else {
            ownPanel
        }
    }

    @ViewBuilder private var ownPanel: some View {
        switch nav.phase {
        case .idle: StartPanel(importing: $importing, roundTrip: $roundTrip, editing: $editing, showMaps: $showMaps, showNearby: $showNearby, showHome: $showHome)
        case .planning: PlanningPanel()
        case .preview: PreviewPanel(editing: $editing)
        case .navigating, .arrived, .free: RidingPanel(showFuel: $showNearby)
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
    @Binding var showNearby: Bool
    @Binding var showHome: Bool
    @State private var query = ""
    @State private var open = false
    /// Only the search: more of the map is seen. It stays so until the panel is pulled up again.
    @AppStorage("startPanelSmall") private var small = false
    /// What was last searched for, not only typed.
    @State private var asked = ""
    @State private var choosing = false
    /// A short link that waits for the rider's yes.
    @State private var link: String?
    @AppStorage(NavEngine.googleKey) private var mayOpen = false
    @FocusState private var typing: Bool

    private var searching: Bool { !query.isEmpty && !nav.results.isEmpty }
    private var nothing: Bool { !nav.searching && nav.results.isEmpty && asked == query }
    private var hasList: Bool { searching || !nav.routes.isEmpty || !nav.recents.isEmpty }

    var body: some View {
        VStack(spacing: 10) {
            Button { withAnimation(.snappy) { if small { small = false } else if hasList { open.toggle() } else { small = true } } } label: {
                Capsule().fill(Theme.inkSecondary.opacity(0.5)).frame(width: 40, height: 5)
                    .frame(maxWidth: .infinity, minHeight: 20).contentShape(Rectangle())
            }
            .accessibilityLabel(hasList ? Text("Saved routes and recent places") : Text("Larger or smaller"))
            .padding(.top, -8).padding(.bottom, -8)
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.inkSecondary)
                TextField("Where to?", text: $query)
                    .submitLabel(.search)
                    .focused($typing)
                    .onSubmit {
                        guard let link = GoogleRoute.link(in: query) else {
                            asked = query
                            return nav.search(query)
                        }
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
            .padding(.horizontal, 14)
            .frame(minHeight: 46)
            .background(Theme.ink.opacity(0.08), in: Capsule())
            ErrorLine()
            if nav.searching && nav.results.isEmpty { ProgressView() }
            if !query.isEmpty && nothing { Text("Nothing found").font(.footnote).foregroundStyle(Theme.inkSecondary) }
            if !searching && !typing && !small {
                if !maps.outdated.isEmpty && maps.job == nil {
                    Button { showMaps = true } label: {
                        Label("Load your maps again: KawaNav then draws them itself and finds places without a network.", systemImage: "arrow.clockwise.circle.fill")
                            .font(.footnote).multilineTextAlignment(.leading).foregroundStyle(Theme.warn)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                // one row, to push sideways: the map keeps the room
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        chip("Round trip", "arrow.triangle.capsulepath") { roundTrip = true }
                        chip("Nearby", "fuelpump.fill") { showNearby = true }
                        chip("Ride home", "house.fill") { if nav.home == nil { showHome = true } else { nav.rideHome() } }
                        chip("Just ride", "speedometer") { if maps.graph == nil { showMaps = true } else { nav.rideFree() } }
                        chip("Import", "square.and.arrow.down") { choosing = true }
                        chip("Offline maps", maps.graph == nil ? "arrow.down.circle" : "checkmark.circle") { showMaps = true }
                    }
                    .padding(.horizontal, 12)
                }
                .padding(.horizontal, -12)
            }
            if hasList && (open || searching) {
                ScrollView { list }
                    .frame(maxHeight: typing ? 220 : 340)
                    .scrollBounceBehavior(.basedOnSize)
            }
        }
        .padding(12)
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .modifier(Floating())
        // up: the search, the buttons, the lists; down the same way
        .gesture(DragGesture(minimumDistance: 15).onEnded { g in
            guard abs(g.translation.height) > 25, abs(g.translation.height) > abs(g.translation.width) else { return }
            withAnimation(.snappy) {
                if g.translation.height < 0 {
                    if small { small = false } else { open = true }
                } else {
                    if open { open = false } else { small = true }
                    typing = false
                }
            }
        })
        .onAppear {
            guard BikeSession.demo, let text = UserDefaults.standard.string(forKey: "demoSearch") else { return }
            query = text
            nav.search(text, asked: false)
        }
        .onChange(of: typing) { _, on in if on { open = true } else if query.isEmpty { open = false } }
        // the maps on the phone answer while it is typed
        .onChange(of: query) { _, text in if text != asked && GoogleRoute.link(in: text) == nil { nav.search(text, asked: false) } }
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

    private func chip(_ title: LocalizedStringKey, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink)
                .lineLimit(1).padding(.horizontal, 14).frame(minHeight: 44)
                .background(Theme.accent.opacity(0.22), in: Capsule())
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            if searching {
                ForEach(nav.results) { hit in
                    row(hit.symbol, hit.place.name, hit.place.detail) { nav.plan(to: hit.place) }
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

/// The speed, the limit as on the sign, and the one coming up with the way to it.
private struct SpeedBadge: View {
    @EnvironmentObject private var nav: NavEngine

    private var tooFast: Bool { nav.speedKmh.flatMap { v in nav.limit.map { v > $0 + LimitAhead.tolerance } } ?? false }

    var body: some View {
        if let speed = nav.speedKmh {
            HStack(spacing: 10) {
                VStack(spacing: -4) {
                    Text(verbatim: "\(speed)").font(Theme.numbers(44)).foregroundStyle(tooFast ? .white : Theme.ink)
                    Text(verbatim: "km/h").font(.caption).foregroundStyle(tooFast ? .white : Theme.inkSecondary)
                }
                .frame(minWidth: 72)
                if let limit = nav.limit { LimitSign(kmh: limit, size: 60) }
                if let next = nav.limitAhead {
                    VStack(spacing: 2) {
                        LimitSign(kmh: next.kmh, size: 40)
                        HStack(spacing: 2) {
                            Image(systemName: next.isLower ? "arrow.down" : "arrow.up").font(.caption2.bold())
                            Text(Format.distance(Double(DashArbiter.roundDistance(next.distance)))).font(Theme.numbers(15)).lineLimit(1)
                        }
                        .fixedSize()
                        .foregroundStyle(tooFast ? .white : next.isLower ? Theme.warn : Theme.inkSecondary)
                    }
                    .transition(.scale.combined(with: .opacity))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text("Speed limit \(next.kmh) in \(Format.distance(next.distance))"))
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(tooFast ? AnyShapeStyle(Color(uiColor: UIColor(rgb: 0xC62828))) : AnyShapeStyle(.regularMaterial),
                        in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 16, y: 4)
            .animation(.snappy, value: nav.limitAhead?.kmh)
            .animation(.snappy, value: tooFast)
        }
    }
}

private struct LimitSign: View {
    let kmh: Int
    let size: CGFloat

    var body: some View { Image(uiImage: MapArt.limit(kmh, size: size)).accessibilityLabel(Text("Speed limit \(kmh)")) }
}

/// What is around: petrol, food, a workshop… The map shows them all; the button leads there, and back to the
/// route after it.
private struct NearbyPanel: View {
    @EnvironmentObject private var nav: NavEngine
    @Binding var kind: MapPlace.Kind
    let found: [NavEngine.Station]?
    @Binding var chosen: NavEngine.Station?
    let see: (NavEngine.Station) -> Void
    let close: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if nav.home != nil && nav.phase != .idle {
                            Button {
                                nav.rideHome()
                                close()
                            } label: {
                                Image(systemName: "house.fill").font(.headline).foregroundStyle(Theme.ink)
                                    .frame(width: 52, height: 44).background(Theme.accent.opacity(0.22), in: Capsule())
                            }
                            .accessibilityLabel(Text("Ride home"))
                        }
                        ForEach(PlaceKinds.around, id: \.self) { k in
                            Button { kind = k } label: {
                                Label { Text(verbatim: PlaceKinds.name(k)) } icon: { Image(systemName: PlaceKinds.symbol(k)) }
                                    .font(.subheadline.weight(.semibold)).padding(.horizontal, 14).frame(minHeight: 44)
                                    .foregroundStyle(kind == k ? Theme.onAccent : Theme.ink)
                                    .background(kind == k ? Theme.accent : Theme.ink.opacity(0.08), in: Capsule())
                            }
                        }
                    }
                }
                .clipShape(Capsule())
                Button(action: close) {
                    Image(systemName: "xmark").font(.headline).foregroundStyle(Theme.ink)
                        .frame(width: 44, height: 44).background(Theme.ink.opacity(0.1), in: Circle())
                }
                .accessibilityLabel(Text("Cancel"))
            }
            if let found, !found.isEmpty {
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(spacing: 0) { ForEach(found) { row($0).id($0.id) } }
                    }
                    .frame(height: min(3.4, Double(found.count)) * 58)
                    .scrollBounceBehavior(.basedOnSize)
                    // one tapped on the map comes into view here
                    .onChange(of: chosen) { _, s in if let s { withAnimation(.snappy) { scroll.scrollTo(s.id, anchor: .top) } } }
                }
            } else if found != nil {
                Text("None found").foregroundStyle(Theme.inkSecondary).frame(minHeight: 58)
            } else {
                ProgressView().frame(minHeight: 58)
            }
        }
        .padding(12)
        .modifier(Floating())
    }

    private func row(_ s: NavEngine.Station) -> some View {
        HStack(spacing: 10) {
            Button {
                chosen = s
                see(s)
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.place.name).font(.headline).foregroundStyle(Theme.ink).lineLimit(1)
                        if !s.place.detail.isEmpty { Text(s.place.detail).font(.footnote).foregroundStyle(Theme.inkSecondary).lineLimit(1) }
                    }
                    Spacer(minLength: 0)
                    Text(Format.distance(s.metres)).font(Theme.numbers(20)).foregroundStyle(Theme.accentText)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text("Shows it on the map"))
            Button {
                nav.detour(to: s.place)
                close()
            } label: {
                Image(systemName: "arrow.triangle.turn.up.right.diamond.fill").font(.title3).foregroundStyle(Theme.onAccent)
                    .frame(width: 56, height: 46).background(Theme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Route there"))
        }
        .padding(.leading, 12).padding(.trailing, 6)
        .frame(height: 58)
        .background(s == chosen ? Theme.accent.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// Where home is: asked once, when the rider first wants to be led there.
struct HomeSheet: View {
    let nav: NavEngine
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    PlaceField(nav: nav, prompt: "Your address or town") { place in
                        nav.home = place
                        dismiss()
                    }
                } footer: {
                    Text("Kept on this phone only. One tap then leads you home, with an offline map also without a network.")
                }
            }
            .navigationTitle("Where is home?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .tint(Theme.accentText)
        .presentationDetents([.medium, .large])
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
                .accessibilityLabel(Text("Nearby"))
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
/// asks for it. With an offline map nobody else is needed.
private struct ConsentView: View {
    @EnvironmentObject private var nav: NavEngine
    @State private var showMaps = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Image(systemName: "map").font(.system(size: 44)).foregroundStyle(Theme.accentText).padding(.top, 40)
                Text("Which map do you want?").font(.title2.bold()).foregroundStyle(Theme.ink)
                choice("arrow.down.circle.fill", "Offline map", "KawaNav's own map, made for motorcycles. Search, routes, petrol stations and speed limits work without a network, and nothing leaves the phone. The region is loaded once.")
                Button("Load an offline map") { showMaps = true }.buttonStyle(PrimaryButtonStyle())
                choice("network", "Apple Maps", "Works at once, but only with a network. KawaNav sends your search, your position, the destination, the corners of a round trip and the roads of an imported route to Apple. Nothing is sent before you agree.")
                Button("Agree and continue") { nav.consent = true }
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 52).foregroundStyle(Theme.accentText)
                    .background(Theme.ink.opacity(0.08), in: Capsule())
                Text("You can have both, and change it in the settings.").font(.footnote).foregroundStyle(Theme.inkSecondary)
            }
            .padding(24)
        }
        .sheet(isPresented: $showMaps) { NavigationStack { OfflineMapsView().toolbar { Button("Done") { showMaps = false } } } }
    }

    private func choice(_ icon: String, _ title: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon).font(.headline).foregroundStyle(Theme.ink)
            Text(text).font(.subheadline).foregroundStyle(Theme.inkSecondary)
        }
        .padding(.top, 8)
    }
}

extension Format {
    /// "58 min", "1 h 24".
    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h " + (minutes % 60 < 10 ? "0" : "") + "\(minutes % 60)"
    }
}
