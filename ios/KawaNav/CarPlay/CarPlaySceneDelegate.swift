import CarPlay
import Combine
import KawaNavCore
import MapKit
import UIKit

/// KawaNav on a CarPlay screen (a car's, or one of the CarPlay displays made for motorcycles): the
/// map with the route, the places ridden to before, a search, and the next maneuver. It shows the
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

    private var nav: NavEngine { AppModel.shared.nav }

    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didConnect interfaceController: CPInterfaceController, to window: CPWindow) {
        interface = interfaceController
        let controller = CarMapViewController()
        window.rootViewController = controller
        map = controller
        mapTemplate.mapDelegate = self
        interfaceController.setRootTemplate(mapTemplate, animated: false, completion: nil)
        nav.watchPosition()
        // @Published tells before the value is set: read it on the next turn of the main queue
        nav.$phase.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.phaseChanged() }.store(in: &subscriptions)
        nav.$route.receive(on: DispatchQueue.main).sink { [weak self] route in
            guard let self else { return }
            self.map?.show(route, overview: self.nav.phase != .navigating)
        }.store(in: &subscriptions)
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
        let distance = Measurement(value: Double(DashArbiter.roundDistance(progress.distanceToNextM)), unit: UnitLength.meters)
        if maneuverAt != next.at {
            maneuverAt = next.at
            let m = CPManeuver()
            m.instructionVariants = [next.instruction]
            m.symbolImage = TurnArt.image(turn: next.turn, size: 120, color: UIColor(rgb: 0x80EE2D))
            m.initialTravelEstimates = CPTravelEstimates(distanceRemaining: distance, timeRemaining: 0)
            maneuver = m
            session.upcomingManeuvers = [m]
        } else if let maneuver {
            session.updateEstimates(CPTravelEstimates(distanceRemaining: distance, timeRemaining: 0), for: maneuver)
        }
        // the time left, from the route's own estimate and the share still to ride
        let share = (nav.route?.distance ?? 0) > 0 ? progress.remainingM / (nav.route?.distance ?? 1) : 0
        mapTemplate.updateEstimates(CPTravelEstimates(
            distanceRemaining: Measurement(value: progress.remainingM, unit: UnitLength.meters),
            timeRemaining: (nav.route?.expectedTravelTime ?? 0) * share), for: trip)
    }

    private func updateButtons() {
        let places = CPBarButton(title: String(localized: "Destinations")) { [weak self] _ in self?.showPlaces() }
        let stop = CPBarButton(title: String(localized: "Stop")) { [weak self] _ in self?.nav.stop() }
        let riding = nav.phase == .navigating || nav.phase == .arrived
        mapTemplate.leadingNavigationBarButtons = riding ? [] : [places]
        mapTemplate.trailingNavigationBarButtons = riding ? [stop] : []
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
        let items = nav.recents.map { place -> CPListItem in
            let item = CPListItem(text: place.name, detailText: place.detail)
            item.handler = { [weak self] _, done in
                self?.nav.plan(to: place)
                self?.interface?.popToRootTemplate(animated: true, completion: nil)
                done()
            }
            return item
        }
        let list = CPListTemplate(title: String(localized: "Destinations"), sections: [CPListSection(items: items)])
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

    /// The map goes with the rider again, after the overview of the route.
    func followRider() {
        loadViewIfNeeded()
        mapView.setUserTrackingMode(.followWithHeading, animated: true)
    }

    /// Draws the route, or takes it away with nil. `overview` shows all of it.
    func show(_ route: MKRoute?, overview: Bool) {
        loadViewIfNeeded()
        if let line { mapView.removeOverlay(line) }
        line = route?.polyline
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
