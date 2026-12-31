import CarPlay
import Combine
import KawaNavCore
import MapKit
import UIKit

/// KawaNav on a CarPlay screen (a car's, or one of the CarPlay displays made for motorcycles): the
/// map with the route, imported routes, the places ridden to before, a search, petrol stations and the
/// next maneuver. The terms of Apple's entitlement: the window draws a map and nothing else, no
/// instruments or other content anywhere on CarPlay (so none of the bike's values; the speed is the phone's and
/// stands with its limit at the edge of the map), maneuvers go through
/// `CPManeuver`, and no other CarPlay entitlement in the same app. It shows the
/// same navigation as the phone and the dash: `NavEngine` is shared, this class only draws it.
///
/// The Kawasaki dash itself is not a CarPlay display; it keeps getting its arrow over Bluetooth.
/// A navigation app on CarPlay needs Apple's `com.apple.developer.carplay-maps` entitlement, which
/// Apple grants on request (see ios/README.md).
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var interface: CPInterfaceController?
    private var map: CarMapViewController?
    private let mapTemplate = CPMapTemplate()
    private var trip: CPTrip?
    private var session: CPNavigationSession?
    /// The maneuvers CarPlay shows now: the next one and the one after it.
    private var shown: [(at: Double, turn: Int, maneuver: CPManeuver)] = []
    private var search: Task<Void, Never>?
    private var found: [PlaceHit] = []
    private var subscriptions = Set<AnyCancellable>()

    private var nav: NavEngine { AppModel.shared.nav }
    private var bike: BikeSession { AppModel.shared.bike }
    private var pass: CarPlayPass { AppModel.shared.carPlay }
    /// Once open, it stays open until the car is left: no ride is cut off.
    private var isOpen = false

    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didConnect interfaceController: CPInterfaceController, to window: CPWindow) {
        interface = interfaceController
        let controller = CarMapViewController(nav: nav)
        window.rootViewController = controller
        map = controller
        mapTemplate.mapDelegate = self
        mapTemplate.guidanceBackgroundColor = UIColor(rgb: 0x1A1C1E)
        interfaceController.setRootTemplate(mapTemplate, animated: false, completion: nil)
        isOpen = false
        pass.objectWillChange.map { _ in () }.prepend(()).receive(on: DispatchQueue.main).sink { [weak self] in
            guard let self, !self.isOpen, self.interface != nil else { return }
            if self.pass.locked { self.showLocked() } else { self.open() }
        }.store(in: &subscriptions)
    }

    /// Not bought: the map only, and once where to buy it. Apple allows no purchase on CarPlay itself.
    private func showLocked() {
        guard let interface, interface.presentedTemplate == nil, mapTemplate.trailingNavigationBarButtons.isEmpty else { return }
        let how = CPBarButton(title: String(localized: "Unlock")) { [weak self] _ in self?.sayHowToUnlock() }
        mapTemplate.trailingNavigationBarButtons = [how]
        sayHowToUnlock()
    }

    private func sayHowToUnlock() {
        let ok = CPAlertAction(title: "OK", style: .default) { [weak self] _ in self?.interface?.dismissTemplate(animated: true, completion: nil) }
        interface?.presentTemplate(CPAlertTemplate(titleVariants: [
            String(localized: "Navigation on CarPlay is an extra. Unlock it in KawaNav on the iPhone, under Settings."),
            String(localized: "Unlock CarPlay on the iPhone"),
        ], actions: [ok]), animated: true, completion: nil)
    }

    private func open() {
        isOpen = true
        if interface?.presentedTemplate != nil { interface?.dismissTemplate(animated: true, completion: nil) }
        mapTemplate.mapButtons = mapButtons()
        nav.watchPosition()
        map?.open()
        // @Published tells before the value is set: read it on the next turn of the main queue
        nav.$phase.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.phaseChanged() }.store(in: &subscriptions)
        nav.$error.compactMap { $0 }.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] text in self?.alert(text) }.store(in: &subscriptions)
        bike.$snapshot.map { $0.lowFuel == true }.removeDuplicates().filter { $0 }.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.fuelIsLow() }.store(in: &subscriptions)
        // the bends and hazards the voice speaks of, seen too
        nav.$spoken.compactMap { $0 }.receive(on: DispatchQueue.main).sink { [weak self] n in self?.show(n) }.store(in: &subscriptions)
        nav.$progress.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.progressChanged() }.store(in: &subscriptions)
    }

    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didDisconnect interfaceController: CPInterfaceController, from window: CPWindow) {
        subscriptions.removeAll()
        nav.unwatchPosition()
        session?.cancelTrip()
        session = nil
        trip = nil
        interface = nil
        map = nil
    }

    // MARK: the navigation's state

    private func phaseChanged() {
        switch nav.phase {
        case .preview:
            guard let trip = makeTrip() else { return }
            self.trip = trip
            mapTemplate.showTripPreviews([trip], textConfiguration: CPTripPreviewTextConfiguration(
                startButtonTitle: String(localized: "Start"), additionalRoutesButtonTitle: nil, overviewButtonTitle: nil))
        case .navigating:
            if session == nil, let trip = trip ?? makeTrip() {
                self.trip = trip
                mapTemplate.hideTripPreviews()
                session = mapTemplate.startNavigationSession(for: trip)
                shown = []
                progressChanged()
            }
        case .free:
            session?.cancelTrip()
            session = nil
            trip = nil
            mapTemplate.hideTripPreviews()
        case .arrived:
            session?.finishTrip()
            session = nil
            trip = nil
        case .idle, .planning:
            if nav.phase == .idle {
                session?.cancelTrip()
                session = nil
                trip = nil
                mapTemplate.hideTripPreviews()
            }
        }
        updateButtons()
    }

    private func makeTrip() -> CPTrip? {
        guard let route = nav.route, let place = nav.destination else { return nil }
        let summary = "\(Format.distance(route.distance)) · \(Format.duration(route.expectedTravelTime))"
        let choice = CPRouteChoice(summaryVariants: [place.name], additionalInformationVariants: [summary],
                                   selectionSummaryVariants: [place.name])
        let destination = MKMapItem(placemark: MKPlacemark(coordinate: place.coordinate))
        destination.name = place.name
        return CPTrip(origin: .forCurrentLocation(), destination: destination, routeChoices: [choice])
    }

    private func progressChanged() {
        guard let session, let trip, let progress = nav.progress, let next = progress.next else { return }
        let distance = measure(progress.distanceToNextM)
        let seconds = progress.distanceToNextM / max(5, nav.location?.speed ?? 0)
        let after = nav.guide?.maneuvers.first { $0.at > next.at }
        let wanted = [next] + (after.map { [$0] } ?? [])
        if !shown.elementsEqual(wanted, by: { $0.at == $1.at && $0.turn == $1.turn }) {
            shown = wanted.map { m in
                if let known = shown.first(where: { $0.at == m.at && $0.turn == m.turn }) { return known }
                let made = maneuver(m, in: m.at - progress.alongM)
                // also for the car's own displays: they get each maneuver once, in the order ridden
                if #available(iOS 17.4, *) { session.add([made]) }
                return (m.at, m.turn, made)
            }
            session.upcomingManeuvers = shown.map(\.maneuver)
        }
        if let first = shown.first {
            session.updateEstimates(CPTravelEstimates(distanceRemaining: distance, timeRemaining: seconds), for: first.maneuver)
        }
        if #available(iOS 17.4, *) {
            let state: CPManeuverState = switch progress.distanceToNextM {
            case ..<60: .execute
            case ..<400: .prepare
            case ..<1500: .initial
            default: .continue
            }
            if session.maneuverState != state { session.maneuverState = state }
        }
        // the time left, from the route's own estimate and the share still to ride
        let share = (nav.route?.distance ?? 0) > 0 ? progress.remainingM / (nav.route?.distance ?? 1) : 0
        mapTemplate.updateEstimates(CPTravelEstimates(
            distanceRemaining: measure(progress.remainingM),
            timeRemaining: (nav.route?.expectedTravelTime ?? 0) * share), for: trip)
    }

    private func maneuver(_ m: Maneuver, in metres: Double) -> CPManeuver {
        let c = CPManeuver()
        c.instructionVariants = [m.text]
        c.symbolImage = TurnArt.image(turn: m.turn, size: CarSize.chosen.arrow, color: UIColor(rgb: 0x80EE2D))
        c.initialTravelEstimates = CPTravelEstimates(distanceRemaining: measure(max(0, metres)),
                                                     timeRemaining: max(0, metres) / max(5, nav.location?.speed ?? 0))
        if #available(iOS 17.4, *) {
            c.maneuverType = CarPlaySceneDelegate.type(of: m.turn)
            c.junctionType = (18...41).contains(m.turn) ? .roundabout : .intersection
            c.trafficSide = nav.leftHandTraffic ? .left : .right
        }
        return c
    }

    /// The dash's turn id (`KawaProtocol.turnNames`) in CarPlay's words.
    @available(iOS 17.4, *)
    private static func type(of turn: Int) -> CPManeuverType {
        let exits: [CPManeuverType] = [
            .roundaboutExit1, .roundaboutExit2, .roundaboutExit3, .roundaboutExit4, .roundaboutExit5, .roundaboutExit6,
            .roundaboutExit7, .roundaboutExit8, .roundaboutExit9, .roundaboutExit10, .roundaboutExit11, .roundaboutExit12,
        ]
        switch turn {
        case 0, 11: return .straightAhead
        case 1: return .leftTurn
        case 2: return .rightTurn
        case 3: return .sharpLeftTurn
        case 4: return .sharpRightTurn
        case 5: return .slightLeftTurn
        case 6: return .slightRightTurn
        case 7, 8: return .uTurn
        case 9, 16: return .keepLeft
        case 10, 17: return .keepRight
        case 12, 13: return .onRamp
        case 14: return .highwayOffRampLeft
        case 15: return .highwayOffRampRight
        case 18...29: return exits[turn - 18]
        case 30...41: return exits[turn - 30]
        case KawaProtocol.turnDeparture: return .startRoute
        case KawaProtocol.turnDestination: return .arriveAtDestination
        default: return .noTurn
        }
    }

    /// Metres up to a kilometre, then kilometres: CarPlay writes the unit it is given.
    private func measure(_ metres: Double) -> Measurement<UnitLength> {
        metres < 1000 ? Measurement(value: Double(DashArbiter.roundDistance(metres)), unit: .meters)
            : Measurement(value: (metres / 100).rounded() / 10, unit: .kilometers)
    }

    private func updateButtons() {
        let places = CPBarButton(title: String(localized: "Destinations")) { [weak self] _ in self?.showPlaces() }
        let stop = CPBarButton(title: String(localized: "Stop")) { [weak self] _ in self?.nav.stop() }
        let fuel = CPBarButton(image: UIImage(systemName: "fuelpump.fill") ?? UIImage()) { [weak self] _ in self?.showFuel() }
        let riding = nav.phase == .navigating || nav.phase == .arrived || nav.phase == .free
        mapTemplate.leadingNavigationBarButtons = [riding ? stop : places]
        mapTemplate.trailingNavigationBarButtons = [fuel]
    }

    // MARK: the map's buttons

    private func mapButtons() -> [CPMapButton] {
        func button(_ symbol: String, _ action: @escaping () -> Void) -> CPMapButton {
            let b = CPMapButton { _ in action() }
            b.image = UIImage(systemName: symbol)
            return b
        }
        return [
            button("location.fill") { [weak self] in self?.map?.followRider() },
            button("plus") { [weak self] in self?.map?.zoom(by: 0.5) },
            button("minus") { [weak self] in self?.map?.zoom(by: 2) },
            button("arrow.up.and.down.and.arrow.left.and.right") { [weak self] in
                self?.mapTemplate.showPanningInterface(animated: true)
            },
        ]
    }

    // MARK: what waits on the way

    private func fuelIsLow() {
        let find = CPAlertAction(title: String(localized: "Petrol stations nearby"), style: .default) { [weak self] _ in self?.showFuel() }
        let later = CPAlertAction(title: String(localized: "Later"), style: .cancel) { _ in }
        mapTemplate.present(navigationAlert: CPNavigationAlert(
            titleVariants: [String(localized: "Fuel is low")],
            subtitleVariants: bike.snapshot.rangeKm.map { ["\(Format.number($0)) km"] },
            image: nil, primaryAction: find, secondaryAction: later, duration: 15), animated: true)
    }

    private func show(_ n: RoadAlerts.Notice) {
        let ok = CPAlertAction(title: "OK", style: .default) { _ in }
        let image: UIImage?
        switch n.what {
        case .bend(let b, _): image = TurnArt.image(turn: b.turn, size: 60, color: UIColor(rgb: 0xFB8C00))
        case .spot(let s): image = UIImage(systemName: Sentences.symbol(s.kind))?.withTintColor(UIColor(rgb: 0xFB8C00), renderingMode: .alwaysOriginal)
        }
        mapTemplate.present(navigationAlert: CPNavigationAlert(
            titleVariants: [Sentences.what(n)], subtitleVariants: [Format.distance(Double(DashArbiter.roundDistance(n.distance)))],
            image: image, primaryAction: ok, secondaryAction: nil, duration: 6), animated: true)
    }

    private func alert(_ text: String) {
        let ok = CPAlertAction(title: "OK", style: .default) { _ in }
        mapTemplate.present(navigationAlert: CPNavigationAlert(titleVariants: [text], subtitleVariants: nil, image: nil,
                                                               primaryAction: ok, secondaryAction: nil, duration: 8), animated: true)
    }

    /// Petrol stations, or something else around the rider, the nearest first.
    private func showFuel(_ kind: MapPlace.Kind = .fuel) {
        guard nav.location != nil else {
            alert(String(localized: "Waiting for your position"))
            return
        }
        Task { @MainActor [weak self] in
            guard let near = await self?.nav.around(kind), let self else { return }
            let items = near.prefix(CPListTemplate.maximumItemCount).map { s -> CPListItem in
                let item = CPListItem(text: s.place.name, detailText: Format.distance(s.metres), image: UIImage(systemName: PlaceKinds.symbol(kind)))
                item.handler = { [weak self] _, done in
                    // the route goes on after it
                    self?.nav.detour(to: s.place)
                    self?.interface?.popToRootTemplate(animated: true, completion: nil)
                    done()
                }
                return item
            }
            let list = CPListTemplate(title: kind == .fuel ? String(localized: "Petrol stations nearby") : PlaceKinds.name(kind), sections: [CPListSection(items: Array(items))])
            list.emptyViewTitleVariants = [String(localized: "None found")]
            self.interface?.pushTemplate(list, animated: true, completion: nil)
        }
    }

    // MARK: destinations

    private func showPlaces() {
        guard nav.consent || nav.maps.graph != nil else {
            let item = CPListItem(text: String(localized: "Open KawaNav on the phone first"),
                                  detailText: String(localized: "Load an offline map there, or allow Apple Maps."))
            interface?.pushTemplate(CPListTemplate(title: String(localized: "Destinations"),
                                                   sections: [CPListSection(items: [item])]), animated: true, completion: nil)
            return
        }
        func start(_ title: String, _ symbol: String, _ action: @escaping (NavEngine) -> Void) -> CPListItem {
            let item = CPListItem(text: title, detailText: nil, image: UIImage(systemName: symbol))
            item.handler = { [weak self] _, done in
                if let nav = self?.nav { action(nav) }
                self?.interface?.popToRootTemplate(animated: true, completion: nil)
                done()
            }
            return item
        }
        var quick: [CPListItem] = []
        if let home = nav.home { quick.append(start(String(localized: "Ride home"), "house.fill") { $0.plan(to: home) }) }
        if nav.maps.graph != nil { quick.append(start(String(localized: "Just ride"), "speedometer") { $0.rideFree() }) }
        for km in [60, 120, 200] {
            quick.append(start(String(localized: "Round trip \("\(km) km")"), "arrow.triangle.capsulepath") { nav in
                guard let here = nav.location else { return nav.fail(String(localized: "Waiting for your position")) }
                var trip = RoundTrip.Request(start: NavEngine.core(here.coordinate), lengthM: Double(km) * 1000)
                trip.seed = UInt64.random(in: 0...1_000_000)
                nav.plan(trip)
            })
        }
        let routes = nav.routes.prefix(12).map { route -> CPListItem in
            let item = CPListItem(text: route.name, detailText: Format.distance(route.line.length))
            item.handler = { [weak self] _, done in
                self?.nav.open(route)
                self?.interface?.popToRootTemplate(animated: true, completion: nil)
                done()
            }
            return item
        }
        let items = nav.recents.map { place -> CPListItem in
            let item = CPListItem(text: place.name, detailText: place.detail)
            item.handler = { [weak self] _, done in
                self?.nav.plan(to: place)
                self?.interface?.popToRootTemplate(animated: true, completion: nil)
                done()
            }
            return item
        }
        let around = [MapPlace.Kind.food, .cafe, .viewpoint, .workshop].map { kind -> CPListItem in
            let item = CPListItem(text: PlaceKinds.name(kind), detailText: nil, image: UIImage(systemName: PlaceKinds.symbol(kind)))
            item.handler = { [weak self] _, done in
                self?.showFuel(kind)
                done()
            }
            return item
        }
        let list = CPListTemplate(title: String(localized: "Destinations"), sections: [
            CPListSection(items: quick),
            CPListSection(items: routes, header: String(localized: "Routes"), sectionIndexTitle: nil),
            CPListSection(items: items, header: String(localized: "Recent"), sectionIndexTitle: nil),
            CPListSection(items: around, header: String(localized: "Nearby"), sectionIndexTitle: nil),
        ].filter { !$0.items.isEmpty })
        list.emptyViewTitleVariants = [String(localized: "No recent places")]
        list.trailingNavigationBarButtons = [CPBarButton(title: String(localized: "Search")) { [weak self] _ in
            let template = CPSearchTemplate()
            template.delegate = self
            self?.interface?.pushTemplate(template, animated: true, completion: nil)
        }]
        interface?.pushTemplate(list, animated: true, completion: nil)
    }
}

extension CarPlaySceneDelegate: CPMapTemplateDelegate {

    func mapTemplate(_ mapTemplate: CPMapTemplate, startedTrip trip: CPTrip, using routeChoice: CPRouteChoice) {
        nav.start()
    }

    /// The maneuvers also go to a car's instrument cluster and head-up display.
    @available(iOS 17.4, *)
    func mapTemplateShouldProvideNavigationMetadata(_ mapTemplate: CPMapTemplate) -> Bool { true }

    func mapTemplateDidCancelNavigation(_ mapTemplate: CPMapTemplate) {
        nav.stop()
    }

    func mapTemplateDidShowPanningInterface(_ mapTemplate: CPMapTemplate) {
        mapTemplate.leadingNavigationBarButtons = []
        mapTemplate.trailingNavigationBarButtons = [CPBarButton(title: String(localized: "Done")) { [weak self] _ in
            self?.mapTemplate.dismissPanningInterface(animated: true)
        }]
    }

    func mapTemplateDidDismissPanningInterface(_ mapTemplate: CPMapTemplate) {
        updateButtons()
    }

    func mapTemplate(_ mapTemplate: CPMapTemplate, panWith direction: CPMapTemplate.PanDirection) {
        map?.pan(x: direction.contains(.left) ? -80 : direction.contains(.right) ? 80 : 0,
                 y: direction.contains(.up) ? -80 : direction.contains(.down) ? 80 : 0)
    }

    /// A finger on the map of a touch screen.
    func mapTemplate(_ mapTemplate: CPMapTemplate, didUpdatePanGestureWithTranslation translation: CGPoint, velocity: CGPoint) {
        map?.pan(x: -translation.x, y: -translation.y, animated: false)
    }
}

extension CarPlaySceneDelegate: CPSearchTemplateDelegate {

    func searchTemplate(_ searchTemplate: CPSearchTemplate, updatedSearchText searchText: String,
                        completionHandler: @escaping ([CPListItem]) -> Void) {
        search?.cancel()
        guard searchText.count >= 2 else {
            completionHandler([])
            return
        }
        let nav = nav
        search = Task { @MainActor [weak self] in
            // the maps on the phone first; Apple only when they know nothing
            var hits = await nav.findOffline(searchText)
            if hits.isEmpty && !Task.isCancelled { hits = await nav.withApple([], searchText) }
            // CarPlay waits for an answer to every letter
            guard let self, !Task.isCancelled else { return completionHandler([]) }
            self.found = Array(hits.prefix(8))
            completionHandler(self.found.enumerated().map { index, hit in
                let row = CPListItem(text: hit.place.name, detailText: hit.place.detail, image: UIImage(systemName: hit.symbol))
                row.userInfo = index
                return row
            })
        }
    }

    func searchTemplate(_ searchTemplate: CPSearchTemplate, selectedResult item: CPListItem,
                        completionHandler: @escaping () -> Void) {
        if let index = item.userInfo as? Int, index < found.count {
            nav.plan(to: found[index].place)
            interface?.popToRootTemplate(animated: true, completion: nil)
        }
        completionHandler()
    }
}

extension CarSize {
    static let key = "carSize"
    /// What the rider chose in the settings.
    static var chosen: CarSize {
        let d = UserDefaults.standard
        return d.object(forKey: key) == nil ? .medium : CarSize(rawValue: d.integer(forKey: key)) ?? .medium
    }
    /// The arrow in CarPlay's panel, in points: the panel is as high as it needs.
    var arrow: CGFloat { self == .small ? 32 : self == .medium ? 44 : 120 }
}

/// The map behind the CarPlay templates: the rider's dot, turned to the way ridden, and the route; the speed and its
/// limit stand at the edge of the screen.
final class CarMapViewController: UIViewController {
    private let mapView = RideMapView()
    private let badge = CarSpeedView()
    private var badgePlaced = false
    private let nav: NavEngine
    private var subscriptions = Set<AnyCancellable>()
    /// Not moved by hand: the map goes with the rider.
    private var follows = true
    private var zoom = 1.0
    private var route: MKPolyline?

    init(nav: NavEngine) {
        self.nav = nav
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("made in code") }

    override func viewDidLoad() {
        super.viewDidLoad()
        mapView.frame = view.bounds
        mapView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        mapView.follow(nav)
        view.addSubview(mapView)
        badge.isHidden = true
        badge.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(badge)
        let maps = nav.maps
        maps.$graph.map { _ in () }.merge(with: maps.$look.map { _ in () }, nav.$consent.map { _ in () }).receive(on: DispatchQueue.main).sink { [weak self] in
            guard let self else { return }
            self.mapView.use(maps.painter, maps.sheets, look: maps.look, consent: self.nav.consent)
        }.store(in: &subscriptions)
        Publishers.CombineLatest4(nav.$phase, nav.$speedKmh, nav.$limit, nav.$limitAhead).receive(on: DispatchQueue.main).sink { [weak self] phase, kmh, limit, next in
            guard let self else { return }
            let hidden = (phase != .navigating && phase != .free) || kmh == nil
            self.badge.show(kmh: kmh ?? 0, limit: limit, next: next)
            guard hidden != self.badge.isHidden else { return }
            self.badge.isHidden = hidden
            self.fit()
        }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).map { _ in CarSize.chosen }.removeDuplicates()
            .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.fit() }.store(in: &subscriptions)
        mapView.showRider(animated: false)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        placeBadge()
        fit()
    }

    /// CarPlay's panels come and go: the route and the rider move to what is left of the map.
    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        fit()
    }

    private var scale: CGFloat = 1

    private func fit() {
        let free = view.bounds.inset(by: view.safeAreaInsets)
        guard free.width > 0, free.height > 0 else { return }
        let new = CarSize.chosen.scale(width: free.width, height: view.bounds.height)
        if abs(new - scale) > 0.01 {
            scale = new
            mapView.riderScale = new
            badge.scale = new
            draw()
        }
        // the rider keeps to the middle of what the speed leaves free
        var covered = view.safeAreaInsets
        if !badge.isHidden { covered.right += CarSize.badgeWidth * scale + CarMapViewController.edge }
        mapView.keepClear(covered)
    }

    private static let edge: CGFloat = 6

    /// In the lower corner away from CarPlay's panels; it steps aside while the map's buttons are there. The dashboard has none.
    private func placeBadge() {
        guard !badgePlaced, let window = view.window else { return }
        badgePlaced = true
        let safe = view.safeAreaLayoutGuide, free = (window as? CPWindow)?.mapButtonSafeAreaLayoutGuide ?? safe
        NSLayoutConstraint.activate([
            badge.trailingAnchor.constraint(equalTo: free.trailingAnchor, constant: -CarMapViewController.edge),
            badge.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -CarMapViewController.edge),
        ])
    }

    /// Shows the navigation from now on: until CarPlay is unlocked there is only the map.
    func open() {
        loadViewIfNeeded()
        // @Published tells before the value is set: read it on the next turn of the main queue
        nav.fixes.receive(on: DispatchQueue.main).sink { [weak self] fix in
            guard let self, self.nav.phase == .navigating || self.nav.phase == .free else { return }
            self.ride(self.nav.view(at: fix))
        }.store(in: &subscriptions)
        nav.$phase.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] phase in
            if phase == .navigating || phase == .free { self?.followRider() }
        }.store(in: &subscriptions)
        nav.$route.map { $0?.polyline }.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] line in
            guard let self else { return }
            self.show(line, overview: self.nav.phase != .navigating)
        }.store(in: &subscriptions)
    }

    /// The next fix while riding.
    private func ride(_ v: (center: CLLocationCoordinate2D, metres: Double, heading: Double, pitch: Double)) {
        guard follows else { return }
        mapView.ride((v.center, v.metres * zoom, v.heading, v.pitch))
    }

    /// The map goes with the rider again, after the overview of the route.
    func followRider() {
        loadViewIfNeeded()
        follows = true
        zoom = 1
        if let fix = nav.location, nav.phase == .navigating || nav.phase == .free { ride(nav.view(at: fix)) } else { mapView.showRider(animated: true) }
    }

    func zoom(by factor: Double) {
        zoom = min(16, max(0.25, zoom * factor)) // stays while riding
        var region = mapView.region
        region.span.latitudeDelta = min(90, max(0.001, region.span.latitudeDelta * factor))
        region.span.longitudeDelta = min(180, max(0.001, region.span.longitudeDelta * factor))
        mapView.setRegion(region, animated: true)
    }

    /// Moves the map by points on the screen.
    func pan(x: CGFloat, y: CGFloat, animated: Bool = true) {
        mapView.leaveRider()
        follows = false
        let middle = CGPoint(x: mapView.bounds.midX + x, y: mapView.bounds.midY + y)
        mapView.setCenter(mapView.convert(middle, toCoordinateFrom: mapView), animated: animated)
    }

    /// Draws the route, or takes it away with nil. `overview` shows all of it.
    func show(_ route: MKPolyline?, overview: Bool) {
        loadViewIfNeeded()
        self.route = route
        draw()
        if let route { if overview { mapView.show(route.boundingMapRect, animated: true) } } else { followRider() }
    }

    /// The route and its end.
    private func draw() {
        var c = MapContents()
        if let route { c.lines.append(.init(key: "route \(ObjectIdentifier(route).hashValue) \(scale)", polyline: route, width: 8 * scale)) }
        if let place = nav.destination, route != nil {
            c.marks.append(.init(key: "goal", at: place.coordinate, image: MapArt.dot("flag.checkered", size: 32 * scale, fill: UIColor(rgb: 0x111111), ink: UIColor(rgb: 0x80EE2D)), label: place.name))
        }
        mapView.show(c)
    }
}
