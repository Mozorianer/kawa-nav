import CarPlay
import Combine
import KawaNavCore
import MapKit
import UIKit

/// KawaNav on a CarPlay screen (a car's, or one of the CarPlay displays made for motorcycles): the
/// map with the route, imported routes, the places ridden to before, a search, petrol stations, the
/// bike's values, and the next maneuver. Apple wants nothing but the map on the map itself, so the bike
/// is in the bar (its range) and on a list of its own. It shows the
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
    private var maneuver: CPManeuver?
    private var maneuverAt: Double?
    private var search: MKLocalSearch?
    private var found: [MKMapItem] = []
    private var subscriptions = Set<AnyCancellable>()

    private var bikeList: CPListTemplate?

    private var nav: NavEngine { AppModel.shared.nav }
    private var bike: BikeSession { AppModel.shared.bike }
    private var rides: RideRecorder { AppModel.shared.rides }

    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didConnect interfaceController: CPInterfaceController, to window: CPWindow) {
        interface = interfaceController
        let controller = CarMapViewController()
        window.rootViewController = controller
        map = controller
        mapTemplate.mapDelegate = self
        mapTemplate.guidanceBackgroundColor = UIColor(rgb: 0x1A1C1E)
        mapTemplate.mapButtons = mapButtons()
        interfaceController.setRootTemplate(mapTemplate, animated: false, completion: nil)
        nav.watchPosition()
        // @Published tells before the value is set: read it on the next turn of the main queue
        nav.fixes.receive(on: DispatchQueue.main).sink { [weak self] fix in
            guard let self, self.nav.phase == .navigating || self.nav.phase == .free else { return }
            self.map?.ride(self.nav.view(at: fix))
        }.store(in: &subscriptions)
        nav.$phase.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.phaseChanged() }.store(in: &subscriptions)
        nav.$route.map { $0?.polyline }.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] line in
            guard let self else { return }
            self.map?.show(line, overview: self.nav.phase != .navigating)
        }.store(in: &subscriptions)
        nav.$error.compactMap { $0 }.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] text in self?.alert(text) }.store(in: &subscriptions)
        bike.$snapshot.map(\.rangeKm).removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateButtons() }.store(in: &subscriptions)
        bike.$snapshot.map { $0.lowFuel == true }.removeDuplicates().filter { $0 }.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.fuelIsLow() }.store(in: &subscriptions)
        // the open bike list keeps up, at a pace a glance can follow
        bike.$live.throttle(for: .seconds(2), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in
                guard let self, let list = self.bikeList, self.interface?.topTemplate === list else { return }
                list.updateSections(self.bikeSections())
            }.store(in: &subscriptions)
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
                maneuverAt = nil
                progressChanged()
            }
            map?.followRider()
        case .free:
            session?.cancelTrip()
            session = nil
            trip = nil
            mapTemplate.hideTripPreviews()
            map?.followRider()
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
        if maneuverAt != next.at {
            maneuverAt = next.at
            let m = CPManeuver()
            m.instructionVariants = [next.text]
            m.symbolImage = TurnArt.image(turn: next.turn, size: 120, color: UIColor(rgb: 0x80EE2D))
            m.initialTravelEstimates = CPTravelEstimates(distanceRemaining: distance, timeRemaining: seconds)
            maneuver = m
            session.upcomingManeuvers = [m]
        } else if let maneuver {
            session.updateEstimates(CPTravelEstimates(distanceRemaining: distance, timeRemaining: seconds), for: maneuver)
        }
        // the time left, from the route's own estimate and the share still to ride
        let share = (nav.route?.distance ?? 0) > 0 ? progress.remainingM / (nav.route?.distance ?? 1) : 0
        mapTemplate.updateEstimates(CPTravelEstimates(
            distanceRemaining: measure(progress.remainingM),
            timeRemaining: (nav.route?.expectedTravelTime ?? 0) * share), for: trip)
    }

    /// Metres up to a kilometre, then kilometres: CarPlay writes the unit it is given.
    private func measure(_ metres: Double) -> Measurement<UnitLength> {
        metres < 1000 ? Measurement(value: Double(DashArbiter.roundDistance(metres)), unit: .meters)
            : Measurement(value: (metres / 100).rounded() / 10, unit: .kilometers)
    }

    private func updateButtons() {
        let places = CPBarButton(title: String(localized: "Destinations")) { [weak self] _ in self?.showPlaces() }
        let stop = CPBarButton(title: String(localized: "Stop")) { [weak self] _ in self?.nav.stop() }
        let range = bike.snapshot.rangeKm.map { "\(Format.number($0)) km" } ?? String(localized: "Bike")
        let info = CPBarButton(title: range) { [weak self] _ in self?.showBike() }
        let riding = nav.phase == .navigating || nav.phase == .arrived || nav.phase == .free
        mapTemplate.leadingNavigationBarButtons = [riding ? stop : places]
        mapTemplate.trailingNavigationBarButtons = [info]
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

    // MARK: the bike

    private func showBike() {
        let list = CPListTemplate(title: bike.bikeName ?? String(localized: "Bike"), sections: bikeSections())
        bikeList = list
        interface?.pushTemplate(list, animated: true, completion: nil)
    }

    private func bikeSections() -> [CPListSection] {
        let s = bike.snapshot, l = bike.live
        func row(_ label: String, _ value: String?) -> CPListItem? {
            value.map { CPListItem(text: $0, detailText: label) }
        }
        let fuel = CPListItem(text: String(localized: "Petrol stations nearby"), detailText: nil,
                              image: UIImage(systemName: "fuelpump.fill"))
        fuel.accessoryType = .disclosureIndicator
        fuel.handler = { [weak self] _, done in
            self?.showFuel()
            done()
        }
        let live = [
            row(String(localized: "Coolant"), l.waterC.map { "\(Int($0)) °C" }),
            row(String(localized: "Range"), s.rangeKm.map { "\(Format.number($0)) km" }),
            row(String(localized: "Odometer"), s.odometerKm.map { "\(Format.number($0)) km" }),
            row(String(localized: "Battery"), s.batteryV.map { "\($0.formatted(.number.precision(.fractionLength(1)))) V" }),
            row(String(localized: "Recording your ride"),
                rides.current.map { "\(Format.distance($0.distanceM)) · \(Format.duration($0.activeS))" }),
        ].compactMap { $0 }
        return [CPListSection(items: [fuel]), CPListSection(items: live, header: linkText, sectionIndexTitle: nil)]
    }

    private var linkText: String {
        bike.state == .ready ? String(localized: "Connected") : String(localized: "Last values, bike not connected")
    }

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

    /// Petrol stations around the rider, the nearest first.
    private func showFuel() {
        guard nav.location != nil else {
            alert(String(localized: "Waiting for your position"))
            return
        }
        Task { @MainActor [weak self] in
            guard let near = await self?.nav.stations(), let self else { return }
            let items = near.prefix(CPListTemplate.maximumItemCount).map { s -> CPListItem in
                let item = CPListItem(text: s.place.name, detailText: Format.distance(s.metres), image: UIImage(systemName: "fuelpump.fill"))
                item.handler = { [weak self] _, done in
                    // the route goes on after it
                    self?.nav.detour(to: s.place)
                    self?.interface?.popToRootTemplate(animated: true, completion: nil)
                    done()
                }
                return item
            }
            let list = CPListTemplate(title: String(localized: "Petrol stations nearby"), sections: [CPListSection(items: Array(items))])
            list.emptyViewTitleVariants = [String(localized: "None found")]
            self.interface?.pushTemplate(list, animated: true, completion: nil)
        }
    }

    // MARK: destinations

    private func showPlaces() {
        guard nav.consent else {
            let item = CPListItem(text: String(localized: "Open KawaNav on the phone first"),
                                  detailText: String(localized: "Routes come from Apple Maps: agree to it there once."))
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
        if nav.maps.graph != nil { quick.append(start(String(localized: "Just ride"), "speedometer") { $0.rideFree() }) }
        for km in [60, 120, 200] {
            quick.append(start(String(localized: "Round trip \("\(km) km")"), "arrow.triangle.capsulepath") { nav in
                guard let here = nav.location else { return nav.fail(String(localized: "Waiting for your position")) }
                var trip = RoundTrip.Request(start: NavEngine.core(here.coordinate), lengthM: Double(km) * 1000)
                trip.seed = UInt64.random(in: 0...1_000_000)
                nav.plan(trip, name: nil)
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
        let list = CPListTemplate(title: String(localized: "Destinations"), sections: [
            CPListSection(items: quick),
            CPListSection(items: routes, header: String(localized: "Routes"), sectionIndexTitle: nil),
            CPListSection(items: items, header: String(localized: "Recent"), sectionIndexTitle: nil),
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
        guard nav.consent, searchText.count >= 3 else {
            completionHandler([])
            return
        }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = searchText
        if let here = nav.location?.coordinate {
            request.region = MKCoordinateRegion(center: here, latitudinalMeters: 200_000, longitudinalMeters: 200_000)
        }
        let s = MKLocalSearch(request: request)
        search = s
        s.start { [weak self] response, _ in
            let items = Array((response?.mapItems ?? []).prefix(8))
            self?.found = items
            completionHandler(items.enumerated().map { index, item in
                let row = CPListItem(text: item.name ?? "", detailText: item.placemark.title)
                row.userInfo = index
                return row
            })
        }
    }

    func searchTemplate(_ searchTemplate: CPSearchTemplate, selectedResult item: CPListItem,
                        completionHandler: @escaping () -> Void) {
        if let index = item.userInfo as? Int, index < found.count {
            nav.plan(to: found[index])
            interface?.popToRootTemplate(animated: true, completion: nil)
        }
        completionHandler()
    }
}

/// The map behind the CarPlay templates: the position, turned to the way ridden, and the route.
final class CarMapViewController: UIViewController, MKMapViewDelegate {
    private let mapView = MKMapView()
    private var line: MKPolyline?

    override func viewDidLoad() {
        super.viewDidLoad()
        mapView.frame = view.bounds
        mapView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        mapView.delegate = self
        mapView.showsUserLocation = true
        mapView.setUserTrackingMode(.followWithHeading, animated: false)
        view.addSubview(mapView)
    }

    /// Not moved by hand: the map goes with the rider.
    private var follows = true
    private var zoom = 1.0

    /// The next fix while riding.
    func ride(_ v: (center: CLLocationCoordinate2D, metres: Double, heading: Double, pitch: Double)) {
        guard follows else { return }
        if mapView.userTrackingMode != .none { mapView.setUserTrackingMode(.none, animated: false) }
        let camera = MKMapCamera(lookingAtCenter: v.center, fromDistance: v.metres * zoom, pitch: v.pitch, heading: v.heading)
        UIView.animate(withDuration: 1, delay: 0, options: [.curveLinear, .allowUserInteraction, .beginFromCurrentState]) { self.mapView.camera = camera }
    }

    /// The map goes with the rider again, after the overview of the route.
    func followRider() {
        loadViewIfNeeded()
        follows = true
        zoom = 1
        mapView.setUserTrackingMode(.followWithHeading, animated: true)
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
        mapView.setUserTrackingMode(.none, animated: false)
        follows = false
        let middle = CGPoint(x: mapView.bounds.midX + x, y: mapView.bounds.midY + y)
        mapView.setCenter(mapView.convert(middle, toCoordinateFrom: mapView), animated: animated)
    }

    /// Draws the route, or takes it away with nil. `overview` shows all of it.
    func show(_ route: MKPolyline?, overview: Bool) {
        loadViewIfNeeded()
        if let line { mapView.removeOverlay(line) }
        line = route
        if let line {
            mapView.addOverlay(line)
            if overview { mapView.setVisibleMapRect(line.boundingMapRect, edgePadding: UIEdgeInsets(top: 40, left: 40, bottom: 40, right: 40),
                                      animated: true) }
        } else {
            followRider()
        }
    }

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        guard let polyline = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
        let renderer = MKPolylineRenderer(polyline: polyline)
        renderer.strokeColor = UIColor(rgb: 0x80EE2D)
        renderer.lineWidth = 7
        return renderer
    }
}
