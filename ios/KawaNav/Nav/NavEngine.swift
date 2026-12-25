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
    /// ISO code, for the side of the road; nil for places saved before it was kept.
    var country: String?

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
    /// A fix less exact or older than this says nothing about being on the route.
    static let usableAccuracyM = 50.0
    static let usableAge: TimeInterval = 10
    /// iOS first hands out the last position it knew, which can be from another place and day.
    static let staleAge: TimeInterval = 60
    /// The navigation ends by itself this long after the arrival: the dash is cleared and the GPS rests.
    static let endAfterArrival: TimeInterval = 60
    private static let consentKey = "mapConsent"
    private static let recentsKey = "recentPlaces"
    private static let speakKey = "speakDirections"
    private static let highwaysKey = "avoidHighways"
    private static let tollsKey = "avoidTolls"

    @Published var phase: Phase = .idle
    @Published private(set) var results: [MKMapItem] = []
    @Published var route: ShownRoute?
    @Published var destination: SavedPlace?
    /// The route from a file that is shown or ridden, nil for one of Apple's.
    @Published var following: SavedRoute?
    /// Starts such a route at its nearest point instead of its beginning.
    @Published var joinNearest = false
    /// The round trip shown was planned from this, for another one like it.
    @Published var trip: RoundTrip.Request?
    @Published var planningTrip = false
    /// What OpenStreetMap says about the surface of the route shown, nil when it is not asked.
    @Published var surface: SurfaceState?
    var surfacing: Task<Void, Never>?
    var tripName: String?
    /// The saved routes, the newest first.
    @Published private(set) var routes: [SavedRoute] = []
    @Published private(set) var progress: RouteGuide.Progress?
    /// Not published: a fix a second would draw every screen anew, and open menus flicker then.
    private(set) var location: CLLocation? {
        didSet { if (location != nil) != located { located = location != nil } }
    }
    /// There is a position.
    @Published private(set) var located = false
    @Published private(set) var authorization: CLAuthorizationStatus = .notDetermined
    @Published var error: String?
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
    private let savedRoutes = SavedRoutes()
    private(set) var guide: RouteGuide?
    private var localSearch: MKLocalSearch?
    var directions: MKDirections?
    /// Looks up the turns of an imported route.
    var checking: Task<Void, Never>?
    /// Where the ride joined the line (metres along it), and the way there.
    var joinedAt = 0.0, approachM = 0.0, approach: [RouteStep] = []
    private var offRoute = 0
    private var announcer = Announcer()
    /// The place to plan to as soon as there is a position.
    private var waitingFor: SavedPlace?
    private var ending: DispatchWorkItem?
    /// Screens that show the position (the phone's map, CarPlay): the GPS rests without any.
    private var watchers = 0
    var leftHandTraffic = false

    override init() {
        super.init()
        manager.delegate = self
        voice.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.activityType = .automotiveNavigation
        authorization = manager.authorizationStatus
        if let data = UserDefaults.standard.data(forKey: NavEngine.recentsKey),
           let saved = try? JSONDecoder().decode([SavedPlace].self, from: data) {
            recents = saved
        }
        routes = savedRoutes.list()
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

    /// A screen with a map appeared: asks for the position (the first time) and follows it.
    func watchPosition() {
        watchers += 1
        startLocating()
    }

    /// That screen went away. Without one, and without a navigation, the GPS rests.
    func unwatchPosition() {
        watchers = max(0, watchers - 1)
        restIfIdle()
    }

    func restIfIdle() {
        guard watchers == 0 && phase != .navigating && phase != .arrived else { return }
        manager.stopUpdatingLocation()
        location = nil // the next route must not start where the phone was then
    }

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
            guard let self, self.localSearch === s else { return } // a newer search is on
            self.results = response?.mapItems ?? []
        }
    }

    func plan(to item: MKMapItem) {
        let mark = item.placemark
        plan(to: SavedPlace(name: item.name ?? mark.title ?? "", detail: mark.title ?? "",
                            latitude: mark.coordinate.latitude, longitude: mark.coordinate.longitude,
                            country: mark.isoCountryCode))
    }

    /// Plans the route from the position to the place and shows it; `start()` rides it.
    func plan(to place: SavedPlace) {
        guard consent else { return }
        ending?.cancel()
        checking?.cancel()
        following = nil
        trip = nil
        surface = nil
        surfacing?.cancel()
        guard let from = location else {
            waitingFor = place // goes on with the first fix
            error = String(localized: "Waiting for your position")
            startLocating()
            return
        }
        waitingFor = nil
        directions?.cancel()
        let d = MKDirections(request: request(from: NavEngine.core(from.coordinate), to: NavEngine.core(place.coordinate), asLine: false))
        directions = d
        let rerouting = phase == .navigating
        if !rerouting {
            phase = .planning
            manager.allowsBackgroundLocationUpdates = false // still on after an arrival
        }
        error = nil
        d.calculate { [weak self] response, failure in
            guard let self, self.directions === d else { return } // stopped, or another place chosen since
            self.directions = nil
            guard let route = response?.routes.first else {
                self.error = failure?.localizedDescription ?? String(localized: "No route found")
                if !rerouting { self.phase = .idle }
                return
            }
            self.leftHandTraffic = NavEngine.drivesLeft(place.country)
            self.destination = place
            self.route = ShownRoute(route)
            self.guide = RouteGuide(steps: NavEngine.steps(route), leftHandTraffic: self.leftHandTraffic)
            self.offRoute = 0
            self.announcer = Announcer()
            self.progress = self.location.flatMap { self.guide?.progress(at: NavEngine.core($0.coordinate)) }
            if !rerouting { self.phase = .preview }
        }
    }

    func start() {
        guard route != nil, let destination else { return }
        if following != nil {
            saveShown()
            joinLine(back: false) // goes on in follow(_:shown:)
            return
        }
        remember(destination)
        setOff()
    }

    /// Rides an imported route: from the start, or again after leaving it.
    func follow(_ g: RouteGuide, shown: ShownRoute) {
        guide = g
        offRoute = 0
        error = nil
        announcer = Announcer()
        if phase != .navigating { setOff() }
        route = shown
        progress = location.flatMap { guide?.progress(at: NavEngine.core($0.coordinate)) }
    }

    func fail(_ text: String) { error = text }

    func store(_ route: SavedRoute) {
        routes.removeAll { $0.id == route.id }
        routes.append(route)
        routes.sort { $0.created > $1.created }
        savedRoutes.save(route)
    }

    func delete(_ route: SavedRoute) {
        routes.removeAll { $0.id == route.id }
        savedRoutes.delete(route)
    }

    private func setOff() {
        phase = .navigating
        if manager.authorizationStatus == .authorizedAlways || manager.authorizationStatus == .authorizedWhenInUse {
            manager.allowsBackgroundLocationUpdates = true
            manager.pausesLocationUpdatesAutomatically = false
        }
        manager.startUpdatingLocation()
    }

    func stop() {
        directions?.cancel()
        directions = nil
        checking?.cancel()
        following = nil
        trip = nil
        planningTrip = false
        surface = nil
        surfacing?.cancel()
        waitingFor = nil
        ending?.cancel()
        error = nil
        voice.stopSpeaking(at: .immediate)
        manager.allowsBackgroundLocationUpdates = false
        route = nil
        guide = nil
        progress = nil
        destination = nil
        phase = .idle
        restIfIdle()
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
        guard phase == .navigating, var g = guide, fix.horizontalAccuracy <= NavEngine.usableAccuracyM,
              -fix.timestamp.timeIntervalSinceNow < NavEngine.usableAge else { return }
        let p = g.progress(at: NavEngine.core(fix.coordinate))
        guide = g
        progress = p
        if p.arrived {
            phase = .arrived
            say(String(localized: "You have arrived"))
            let end = DispatchWorkItem { [weak self] in
                if self?.phase == .arrived { self?.stop() }
            }
            ending = end
            DispatchQueue.main.asyncAfter(deadline: .now() + NavEngine.endAfterArrival, execute: end)
            return
        }
        // off the route for a while: plan again from here
        offRoute = p.offRouteM > NavEngine.offRouteM ? offRoute + 1 : 0
        // (one request at a time: a slow one is waited for, not replaced)
        if offRoute >= NavEngine.offRouteFixes, directions == nil, let destination {
            offRoute = 0
            if following != nil { joinLine(back: true) } else { plan(to: destination) }
            return
        }
        if let next = p.next, !next.instruction.isEmpty {
            switch announcer.call(at: next.at, distance: p.distanceToNextM, speed: fix.speed) {
            case .ahead(let metres): say(String(localized: "In \(metres) metres: \(next.instruction)"))
            case .now: say(next.instruction)
            case nil: break
            }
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

    /// `asLine`: a piece of an imported route, whose roads are the rider's choice already.
    func request(from a: Coordinate, to b: Coordinate, asLine: Bool) -> MKDirections.Request {
        let item = { (c: Coordinate) in
            MKMapItem(placemark: MKPlacemark(coordinate: .init(latitude: c.latitude, longitude: c.longitude)))
        }
        let r = MKDirections.Request()
        r.source = item(a)
        r.destination = item(b)
        r.transportType = .automobile
        r.highwayPreference = avoidHighways && !asLine ? .avoid : .any
        r.tollPreference = avoidTolls && !asLine ? .avoid : .any
        return r
    }

    static func steps(_ route: MKRoute) -> [RouteStep] {
        route.steps.map { RouteStep(path: coordinates(of: $0.polyline), instruction: $0.instructions) }
    }

    /// The side of the road in that country, or in the phone's region when it is not known.
    static func drivesLeft(_ country: String?) -> Bool {
        guard let code = country ?? Locale.current.region?.identifier else { return false }
        return leftHandCountries.contains(code.uppercased())
    }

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
        guard let fix = locations.last, fix.horizontalAccuracy >= 0,
              -fix.timestamp.timeIntervalSinceNow < NavEngine.staleAge else { return }
        location = fix
        if let place = waitingFor { plan(to: place) }
        follow(fix)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}

extension NavEngine: AVSpeechSynthesizerDelegate {

    /// The sentence is over: the music goes back to its volume.
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        releaseAudio()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        releaseAudio()
    }

    private func releaseAudio() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.voice.isSpeaking else { return }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}
