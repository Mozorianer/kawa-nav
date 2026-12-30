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

/// KawaNav's navigation on iOS: a route followed with the phone's GPS, the next maneuver handed to the
/// dash (through `DashArbiter`) and to CarPlay.
///
/// iOS lets no app read another app's notifications, so the arrows cannot come from Google Maps as on
/// Android. Where the rider has loaded an offline map, KawaNav's own router works the way out on the phone;
/// elsewhere it comes from MapKit. That sends the start and the destination to Apple, as a search does:
/// nothing is searched or planned until the rider has agreed to it (`consent`).
/// Main thread only.
final class NavEngine: NSObject, ObservableObject {

    enum Phase: Equatable {
        case idle, planning, preview, navigating, arrived
        /// Riding without a destination.
        case free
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
    @Published private(set) var results: [PlaceHit] = []
    /// A search is on that nothing has come of yet.
    @Published private(set) var searching = false
    @Published var route: ShownRoute?
    @Published var destination: SavedPlace?
    /// The route from a file that is shown or ridden, nil for one of Apple's.
    @Published var following: SavedRoute?
    /// Starts such a route at its nearest point instead of its beginning.
    @Published var joinNearest = false
    /// The round trip shown was planned from this, for another one like it.
    @Published var trip: RoundTrip.Request?
    @Published var planningTrip = false
    /// What waits on the way shown or ridden.
    @Published var report: RoadReport?
    /// The next bend or hazard, to be seen; and the last one said.
    @Published var notice: RoadAlerts.Notice?
    @Published var spoken: RoadAlerts.Notice?
    @Published var speedKmh: Int?
    /// The road's speed limit, nil when it is not known.
    @Published var limit: Int?
    /// The one coming up, when it is near.
    @Published var limitAhead: LimitAhead?
    /// Where the rider wants to be led home to.
    @Published var home: SavedPlace? = NavEngine.load("homePlace") {
        didSet { UserDefaults.standard.set(home.flatMap { try? JSONEncoder().encode($0) }, forKey: "homePlace") }
    }
    /// The way shown comes from the offline map.
    @Published var isOffline = false
    /// The route a stop on the way interrupts.
    @Published var resume: Resume?
    var alerts = RoadAlerts()
    var looking: Task<Void, Never>?
    /// The road ahead while riding without a destination.
    var freePath: RouteGuide?
    var freeAlong = 0.0
    var lookingAhead = false
    /// The places it was planned with.
    var tripPlaces = TripPlaces()
    /// What the form was last sent with: opened again, it still holds the places.
    var lastPlaces = TripPlaces()
    /// The places of a shared route, for the trip form to open with.
    @Published var shared: TripPlaces?
    /// A link from the share extension; it waits until there is no ride under way.
    @Published var sharedLink: String?
    /// The saved routes, the newest first.
    @Published private(set) var routes: [SavedRoute] = []
    @Published var progress: RouteGuide.Progress?
    /// Not published: a fix a second would draw every screen anew, and open menus flicker then.
    private(set) var location: CLLocation? {
        didSet { if (location != nil) != located { located = location != nil } }
    }
    /// Each fix, for the maps that go with the rider.
    let fixes = PassthroughSubject<CLLocation, Never>()
    /// The last course while moving: at a red light the map must not spin.
    private(set) var course = 0.0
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

    /// Which roads an offline route takes to a place.
    @Published var style = RouteProfile.Kind(rawValue: UserDefaults.standard.integer(forKey: "routeStyle")) ?? .fastest {
        didSet { UserDefaults.standard.set(style.rawValue, forKey: "routeStyle") }
    }
    @Published var avoidGravel = UserDefaults.standard.object(forKey: "avoidGravel") as? Bool ?? true {
        didSet { UserDefaults.standard.set(avoidGravel, forKey: "avoidGravel") }
    }
    @Published var avoidRough = UserDefaults.standard.object(forKey: "avoidRough") as? Bool ?? true {
        didSet { UserDefaults.standard.set(avoidRough, forKey: "avoidRough") }
    }
    @Published var avoidObstacles = UserDefaults.standard.object(forKey: "avoidObstacles") as? Bool ?? true {
        didSet { UserDefaults.standard.set(avoidObstacles, forKey: "avoidObstacles") }
    }
    @Published var warnBends = RoadAlerts.Bends(rawValue: UserDefaults.standard.object(forKey: "warnBends") as? Int ?? 2) ?? .sharp {
        didSet { UserDefaults.standard.set(warnBends.rawValue, forKey: "warnBends") }
    }
    @Published var warnHazards = UserDefaults.standard.object(forKey: "warnHazards") as? Bool ?? true {
        didSet { UserDefaults.standard.set(warnHazards, forKey: "warnHazards") }
    }
    @Published var bendsOnDash = UserDefaults.standard.bool(forKey: "bendsOnDash") {
        didSet { UserDefaults.standard.set(bendsOnDash, forKey: "bendsOnDash") }
    }

    let maps: OfflineMaps
    let manager = CLLocationManager()
    private let voice = AVSpeechSynthesizer()
    private let savedRoutes = SavedRoutes()
    private(set) var guide: RouteGuide?
    private var finding: Task<Void, Never>?
    /// A way being asked for; one at a time.
    var asking: Task<Void, Never>?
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

    init(maps: OfflineMaps) {
        self.maps = maps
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
        guard watchers == 0 && phase != .navigating && phase != .arrived && phase != .free else { return }
        manager.stopUpdatingLocation()
        location = nil // the next route must not start where the phone was then
    }

    func startLocating() {
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        manager.startUpdatingLocation()
    }

    // MARK: search and route

    /// Looks for the text: on the phone at once, `asked` (the rider tapped Search) also at Apple.
    func search(_ text: String, asked: Bool = true) {
        finding?.cancel()
        let query = text.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else {
            results = []
            searching = false
            return
        }
        searching = asked
        finding = Task { @MainActor [weak self] in
            // typing goes on: not for every letter
            if !asked { try? await Task.sleep(for: .seconds(0.15)) }
            guard !Task.isCancelled, let own = await self?.findOffline(query), !Task.isCancelled else { return }
            self?.results = own
            guard asked, let all = await self?.withApple(own, query), !Task.isCancelled else { return }
            self?.results = all
            self?.searching = false
        }
    }

    private static func load(_ key: String) -> SavedPlace? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(SavedPlace.self, from: $0) }
    }

    /// Plans the route from the position to the place and shows it; `start()` rides it.
    func plan(to place: SavedPlace) {
        ending?.cancel()
        checking?.cancel()
        following = nil
        trip = nil
        resume = nil
        if phase == .free { stop() }
        calculate(to: place)
    }

    /// The way to the place; while navigating the ride goes on with it. `riding` sets off at once.
    func calculate(to place: SavedPlace, riding: Bool = false) {
        guard let from = location else {
            waitingFor = place // goes on with the first fix
            error = String(localized: "Waiting for your position")
            startLocating()
            return
        }
        waitingFor = nil
        asking?.cancel()
        let rerouting = phase == .navigating || riding
        if !rerouting {
            phase = .planning
            manager.allowsBackgroundLocationUpdates = false // still on after an arrival
        }
        error = nil
        leftHandTraffic = NavEngine.drivesLeft(place.country)
        let course = from.speed > 3 && from.course >= 0 ? from.course : nil
        asking = Task { @MainActor [weak self] in
            let answer = await self?.ask(NavEngine.core(from.coordinate), NavEngine.core(place.coordinate), asLine: false, course: course)
            guard let self, !Task.isCancelled else { return } // stopped, or another place chosen since
            self.asking = nil
            guard case .ways(let ways)? = answer, let way = ways.first else {
                self.error = if case .none? = answer { String(localized: "No route found") } else {
                    self.noWay
                }
                if !rerouting { self.phase = .idle }
                // no way to the stop: the ride goes on as it was
                if let on = self.resume, self.destination != place {
                    self.following = on.following
                    self.resume = nil
                }
                return
            }
            let guide = RouteGuide(steps: way.steps, leftHandTraffic: self.leftHandTraffic)
            self.destination = place
            self.isOffline = way.offline
            self.route = ShownRoute(guide.path, distance: guide.length, time: way.seconds)
            self.guide = guide
            self.offRoute = 0
            self.announcer = Announcer()
            self.progress = self.location.flatMap { self.guide?.progress(at: NavEngine.core($0.coordinate)) }
            self.lookAhead(guide.path, turns: guide.maneuvers)
            if !rerouting { self.phase = .preview }
            if riding { self.setOff() }
        }
    }

    /// The same place again, after a change of what the roads should be like.
    func planAgain() {
        guard phase == .preview, following == nil, let destination else { return }
        calculate(to: destination)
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
        lookAhead(g.path, turns: g.maneuvers)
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

    func setOff(_ ride: Phase = .navigating) {
        phase = ride
        if manager.authorizationStatus == .authorizedAlways || manager.authorizationStatus == .authorizedWhenInUse {
            manager.allowsBackgroundLocationUpdates = true
            manager.pausesLocationUpdatesAutomatically = false
        }
        manager.startUpdatingLocation()
    }

    func stop() {
        asking?.cancel()
        asking = nil
        resume = nil
        isOffline = false
        forgetRoad()
        checking?.cancel()
        following = nil
        trip = nil
        planningTrip = false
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
        guard fix.horizontalAccuracy <= NavEngine.usableAccuracyM,
              -fix.timestamp.timeIntervalSinceNow < NavEngine.usableAge else { return }
        if phase == .free { followFree(fix) }
        guard phase == .navigating, var g = guide else { return }
        let p = g.progress(at: NavEngine.core(fix.coordinate))
        guide = g
        progress = p
        if p.arrived && asking == nil {
            if resume != nil {
                // a stop on the way, for petrol: the route goes on from there
                say(String(localized: "You have arrived"))
                _ = goOn()
                return
            }
            phase = .arrived
            notice = nil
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
        if offRoute >= NavEngine.offRouteFixes, asking == nil, let destination {
            offRoute = 0
            if following != nil { joinLine(back: true) } else { calculate(to: destination) }
            return
        }
        // (the maneuver's own sentence comes first)
        watchRoad(fix, at: p.alongM, turnAt: p.next?.at ?? .infinity)
        if let next = p.next, !next.instruction.isEmpty {
            switch announcer.call(at: next.at, distance: p.distanceToNextM, speed: fix.speed) {
            case .ahead(let metres):
                let then = g.following(next)
                say(Sentences.spoken(next, then: then, in: metres, known: false))
                if let then { announcer.mention(at: then.at) }
            case .now:
                let known = announcer.saidAhead, then = g.following(next)
                say(Sentences.spoken(next, then: then, in: nil, known: known))
                if let then { announcer.mention(at: then.at) }
            case nil: break
            }
        }
    }

    func say(_ text: String) {
        guard speak else { return }
        speakNow(text)
    }

    /// How the voice sounds, for the settings.
    func trySpeaking() {
        voice.stopSpeaking(at: .immediate)
        speakNow(String(localized: "In 300 metres, turn right, then keep left"))
    }

    private func speakNow(_ text: String) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = Voices.current
        // over the music, which is turned down for the sentence
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .voicePrompt,
                                                         options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        voice.speak(utterance)
    }

    // MARK: helpers

    /// How the map looks while riding: the way ridden is up (not the phone's compass, which a pocket or a
    /// steel tank turns), the rider in the lower part, farther ahead the faster it goes.
    func view(at fix: CLLocation) -> (center: CLLocationCoordinate2D, metres: Double, heading: Double, pitch: Double) {
        let metres = 450 + 28 * max(0, min(45, fix.speed)), ahead = metres * 0.1, a = course * .pi / 180
        let c = fix.coordinate
        return (.init(latitude: c.latitude + ahead * cos(a) / 111_195,
                      longitude: c.longitude + ahead * sin(a) / (111_195 * max(0.1, cos(c.latitude * .pi / 180)))), metres, course, 45)
    }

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
        if fix.course >= 0 && fix.speed > 1.5 { course = fix.course }
        fixes.send(fix)
        if let place = waitingFor { calculate(to: place) }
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
