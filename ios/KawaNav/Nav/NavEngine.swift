import AVFoundation
import Combine
import CoreLocation
import Foundation
import KawaNavCore
import MapKit

/// A place ridden to before, kept for the next time (on the phone only).
struct SavedPlace: Codable, Identifiable, Equatable {
    var id: String { "\(latitude),\(longitude)" }
    let name: String
    let detail: String
    let latitude: Double
    let longitude: Double

    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
}

/// KawaNav's navigation on iOS: a route from Apple Maps' directions service, followed with the
/// phone's GPS, the next maneuver handed to the dash (through `DashArbiter`) and to CarPlay.
///
/// On Android the arrows come from Google Maps' notification or from KawaNav's own offline router.
/// iOS lets no app read another app's notifications, and the offline router is not ported yet, so
/// the route comes from MapKit. That sends the start and the destination to Apple: nothing is
/// searched or planned until the rider has agreed to it (`consent`), as with the map on Android.
/// Main thread only.
final class NavEngine: NSObject, ObservableObject {

    enum Phase: Equatable {
        case idle, planning, preview, navigating, arrived
    }

    /// Off the route by more than this, for this many fixes in a row: a new route is planned.
    static let offRouteM = 50.0
    static let offRouteFixes = 5
    /// The maneuver is spoken once it is this close.
    static let speakWithinM = 250.0
    private static let consentKey = "mapConsent"
    private static let recentsKey = "recentPlaces"
    private static let speakKey = "speakDirections"
    private static let highwaysKey = "avoidHighways"
    private static let tollsKey = "avoidTolls"

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var results: [MKMapItem] = []
    @Published private(set) var route: MKRoute?
    @Published private(set) var destination: SavedPlace?
    @Published private(set) var progress: RouteGuide.Progress?
    @Published private(set) var location: CLLocation?
    @Published private(set) var authorization: CLAuthorizationStatus = .notDetermined
    @Published private(set) var error: String?
    @Published private(set) var recents: [SavedPlace] = []
    /// The rider agreed to searches and routes being asked from Apple.
    @Published var consent = UserDefaults.standard.bool(forKey: NavEngine.consentKey) {
        didSet { UserDefaults.standard.set(consent, forKey: NavEngine.consentKey) }
    }
    @Published var speak = UserDefaults.standard.object(forKey: NavEngine.speakKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(speak, forKey: NavEngine.speakKey) }
    }
    @Published var avoidHighways = UserDefaults.standard.bool(forKey: NavEngine.highwaysKey) {
        didSet { UserDefaults.standard.set(avoidHighways, forKey: NavEngine.highwaysKey) }
    }
    @Published var avoidTolls = UserDefaults.standard.bool(forKey: NavEngine.tollsKey) {
        didSet { UserDefaults.standard.set(avoidTolls, forKey: NavEngine.tollsKey) }
    }

    private let manager = CLLocationManager()
    private let voice = AVSpeechSynthesizer()
    private var guide: RouteGuide?
    private var localSearch: MKLocalSearch?
    private var directions: MKDirections?
    private var offRoute = 0
    private var spokenAt: Double?
    private var leftHandTraffic = false

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.activityType = .automotiveNavigation
        authorization = manager.authorizationStatus
        if let data = UserDefaults.standard.data(forKey: NavEngine.recentsKey),
           let saved = try? JSONDecoder().decode([SavedPlace].self, from: data) {
            recents = saved
        }
    }

    /// What goes to the dash now: the next maneuver while navigating, else nothing.
    var dashNav: DashArbiter.Nav? {
        switch phase {
        case .navigating:
            guard let p = progress, let next = p.next else { return nil }
            return .init(turn: next.turn, distanceM: p.distanceToNextM)
        case .arrived:
            return .init(turn: KawaProtocol.turnDestination, distanceM: 0, arrived: true)
        default:
            return nil
        }
    }

    // MARK: position

    /// Asks for the position (once the rider opens the map) and starts following it.
    func startLocating() {
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        manager.startUpdatingLocation()
    }

    // MARK: search and route

    func search(_ text: String) {
        localSearch?.cancel()
        let query = text.trimmingCharacters(in: .whitespaces)
        guard consent, !query.isEmpty else {
            results = []
            return
        }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        if let c = location?.coordinate {
            request.region = MKCoordinateRegion(center: c, latitudinalMeters: 200_000, longitudinalMeters: 200_000)
        }
        let s = MKLocalSearch(request: request)
        localSearch = s
        s.start { [weak self] response, _ in
            self?.results = response?.mapItems ?? []
        }
    }

    func plan(to item: MKMapItem) {
        let mark = item.placemark
        plan(to: SavedPlace(name: item.name ?? mark.title ?? "", detail: mark.title ?? "",
                            latitude: mark.coordinate.latitude, longitude: mark.coordinate.longitude),
             country: mark.isoCountryCode)
    }

    /// Plans the route from the position to the place and shows it; `start()` rides it.
    func plan(to place: SavedPlace, country: String? = nil, thenStart: Bool = false) {
        guard consent else { return }
        guard let from = location else {
            error = String(localized: "Waiting for your position")
            startLocating()
            return
        }
        directions?.cancel()
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: from.coordinate))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: place.coordinate))
        request.transportType = .automobile
        request.highwayPreference = avoidHighways ? .avoid : .any
        request.tollPreference = avoidTolls ? .avoid : .any
        let d = MKDirections(request: request)
        directions = d
        let rerouting = phase == .navigating
        if !rerouting { phase = .planning }
        error = nil
        d.calculate { [weak self] response, failure in
            guard let self else { return }
            guard let route = response?.routes.first else {
                self.error = failure?.localizedDescription ?? String(localized: "No route found")
                if !rerouting { self.phase = .idle }
                return
            }
            if let country { self.leftHandTraffic = NavEngine.leftHandCountries.contains(country.uppercased()) }
            self.destination = place
            self.route = route
            self.guide = RouteGuide(steps: route.steps.map { step in
                RouteStep(path: NavEngine.coordinates(of: step.polyline), instruction: step.instructions)
            }, leftHandTraffic: self.leftHandTraffic)
            self.offRoute = 0
            self.spokenAt = nil
            self.progress = self.location.flatMap { self.guide?.progress(at: NavEngine.core($0.coordinate)) }
            if !rerouting { self.phase = .preview }
            if thenStart { self.start() }
        }
    }

    func start() {
        guard route != nil, let destination else { return }
        remember(destination)
        phase = .navigating
        if manager.authorizationStatus == .authorizedAlways || manager.authorizationStatus == .authorizedWhenInUse {
            manager.allowsBackgroundLocationUpdates = true
            manager.pausesLocationUpdatesAutomatically = false
        }
        manager.startUpdatingLocation()
    }

    func stop() {
        directions?.cancel()
        voice.stopSpeaking(at: .immediate)
        manager.allowsBackgroundLocationUpdates = false
        route = nil
        guide = nil
        progress = nil
        destination = nil
        phase = .idle
    }

    private func remember(_ place: SavedPlace) {
        recents.removeAll { $0.id == place.id }
        recents.insert(place, at: 0)
        if recents.count > 12 { recents.removeLast(recents.count - 12) }
        if let data = try? JSONEncoder().encode(recents) {
            UserDefaults.standard.set(data, forKey: NavEngine.recentsKey)
        }
    }

    func forgetRecents() {
        recents = []
        UserDefaults.standard.removeObject(forKey: NavEngine.recentsKey)
    }

    // MARK: following the route

    private func follow(_ fix: CLLocation) {
        guard phase == .navigating, var g = guide else { return }
        let p = g.progress(at: NavEngine.core(fix.coordinate))
        guide = g
        progress = p
        if p.arrived {
            phase = .arrived
            say(String(localized: "You have arrived"))
            return
        }
        // off the route for a while: plan again from here
        offRoute = p.offRouteM > NavEngine.offRouteM ? offRoute + 1 : 0
        if offRoute >= NavEngine.offRouteFixes, let destination {
            offRoute = 0
            plan(to: destination)
            return
        }
        if let next = p.next, p.distanceToNextM < NavEngine.speakWithinM, spokenAt != next.at,
           !next.instruction.isEmpty {
            spokenAt = next.at
            say(next.instruction)
        }
    }

    private func say(_ text: String) {
        guard speak else { return }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: Locale.preferredLanguages.first)
        // over the music, which is turned down for the sentence
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .voicePrompt,
                                                         options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        voice.speak(utterance)
    }

    // MARK: helpers

    static func core(_ c: CLLocationCoordinate2D) -> Coordinate {
        Coordinate(latitude: c.latitude, longitude: c.longitude)
    }

    static func coordinates(of line: MKPolyline) -> [Coordinate] {
        var points = [CLLocationCoordinate2D](repeating: kCLLocationCoordinate2DInvalid, count: line.pointCount)
        line.getCoordinates(&points, range: NSRange(location: 0, length: line.pointCount))
        return points.map(core)
    }

    /// Countries that drive on the left: their roundabouts turn clockwise.
    static let leftHandCountries: Set<String> = [
        "GB", "IE", "MT", "CY", "JP", "AU", "NZ", "IN", "PK", "BD", "LK", "NP", "TH", "MY", "SG", "ID", "HK",
        "ZA", "KE", "TZ", "UG", "ZM", "ZW", "BW", "NA", "MZ", "MU", "JM", "TT", "BB", "BS", "FJ",
    ]
}

extension NavEngine: CLLocationManagerDelegate {

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorization = manager.authorizationStatus
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let fix = locations.last, fix.horizontalAccuracy >= 0 else { return }
        location = fix
        follow(fix)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
