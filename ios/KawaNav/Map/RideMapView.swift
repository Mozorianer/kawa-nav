import Combine
import KawaNavCore
import MapKit
import SwiftUI
import UIKit

/// What a map shows besides the land: lines and marks, each with a key that stays the same while it does.
struct MapContents {
    struct Line {
        let key: String
        let polyline: MKPolyline
        var colour = UIColor(rgb: 0x80EE2D)
        var width: CGFloat = 6
        /// A dark edge, so that it stands out from the roads.
        var edged = true
    }

    struct Mark {
        let key: String
        let at: CLLocationCoordinate2D
        let image: UIImage
        var label = ""
        var action: (() -> Void)?
    }

    var lines: [Line] = []
    var marks: [Mark] = []
}

/// The map of the phone and of CarPlay: KawaNav's own where there is an offline map, Apple's elsewhere if the
/// rider agreed to it. The rider is a motorcycle turned to the way it goes.
final class RideMapView: MKMapView, MKMapViewDelegate, UIGestureRecognizerDelegate {
    enum Look: Int { case own, apple }

    /// Only a tap, a long press or a mark of the map that was tapped.
    var tapped: ((CLLocationCoordinate2D) -> Void)?
    var pressed: ((CLLocationCoordinate2D) -> Void)?
    var chosePlace: ((MapPlace) -> Void)?
    /// The rider moved the map.
    var movedByHand: (() -> Void)?
    var moved: ((CLLocationCoordinate2D) -> Void)?
    /// The speed and its limit beside the rider: CarPlay has no other place for them.
    var showsSpeed = false
    /// How large the rider and what stands beside it are drawn (`CarSize`).
    var riderScale: CGFloat = 1 {
        didSet { if riderScale != oldValue { rider.scale = riderScale; if showsSpeed { rider.tell(speed, dark: dark) } } }
    }

    private var painter: MapPainter?
    private var sheets: [MapSheet] = []
    private var look = Look.own
    private var mayAskApple = false
    private var tiles: MapTiles?
    private var overlayKeys: [String: [MKPolyline]] = [:]
    private var styles: [ObjectIdentifier: (colour: UIColor, width: CGFloat)] = [:]
    private var marks: [String: Mark] = [:]
    private var labels: [String: Label] = [:]
    private var course = 0.0
    private let rider = RiderView()
    /// Where it is, nil while nobody knows.
    private var spot: Spot?
    /// The map goes with the rider: until it is moved by hand or shows something else.
    private var staysWithRider = false { didSet { if staysWithRider { shown = nil } } }
    /// What was last asked to be seen as a whole, until the map is moved.
    private var shown: MKMapRect?
    /// The camera comes with each fix of a ride.
    private var leading = false
    private var fixes: AnyCancellable?
    private var speed: (kmh: Int?, limit: Int?, next: LimitAhead?) = (nil, nil, nil)

    private final class Spot: NSObject, MKAnnotation {
        @objc dynamic var coordinate: CLLocationCoordinate2D
        init(_ c: CLLocationCoordinate2D) { coordinate = c }
    }

    private final class Mark: NSObject, MKAnnotation {
        @objc dynamic var coordinate: CLLocationCoordinate2D
        var mark: MapContents.Mark

        init(_ mark: MapContents.Mark) {
            self.mark = mark
            coordinate = mark.at
        }
    }

    private final class Label: NSObject, MKAnnotation {
        let coordinate: CLLocationCoordinate2D
        let place: MapPlace

        init(_ place: MapPlace) {
            self.place = place
            coordinate = .init(latitude: place.position.latitude, longitude: place.position.longitude)
        }
    }

    init() {
        super.init(frame: .zero)
        delegate = self
        showsCompass = false // drawn with the app's own buttons
        showsScale = false
        isPitchEnabled = true
        let tap = UITapGestureRecognizer(target: self, action: #selector(tap(_:)))
        tap.delegate = self
        addGestureRecognizer(tap)
        let press = UILongPressGestureRecognizer(target: self, action: #selector(press(_:)))
        press.delegate = self
        addGestureRecognizer(press)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: RideMapView, _: UITraitCollection) in view.dress(anew: true) }
    }

    required init?(coder: NSCoder) { fatalError("made in code") }

    // MARK: the land

    private var dark: Bool { traitCollection.userInterfaceStyle != .light }

    /// The offline maps to draw from, which look the rider wants, and whether Apple may be asked.
    func use(_ painter: MapPainter?, _ sheets: [MapSheet], look: Look, consent: Bool) {
        let same = painter === self.painter && look == self.look && consent == mayAskApple
        self.painter = painter
        self.sheets = sheets
        self.look = look
        mayAskApple = consent
        if !same || tiles == nil { dress(anew: !same) }
    }

    /// The own map lies over Apple's where it knows the land, and everywhere when Apple is not to be asked.
    private var wantsOwn: Bool {
        guard mayAskApple else { return true }
        guard look == .own, let painter, !sheets.isEmpty else { return false }
        let c = centerCoordinate
        return zoom >= 6 && CLLocationCoordinate2DIsValid(c) && painter.covers(Coordinate(latitude: c.latitude, longitude: c.longitude))
    }

    private func dress(anew: Bool) {
        let own = wantsOwn
        if let tiles, !own || anew {
            removeOverlay(tiles)
            self.tiles = nil
        }
        if own, tiles == nil {
            let t = MapTiles(painter ?? MapPainter(graph: nil, sheets: []), dark: dark)
            tiles = t
            insertOverlay(t, at: 0, level: .aboveLabels)
        }
        if anew {
            removeAnnotations(Array(labels.values))
            labels = [:]
            blocks = [:]
        }
        name()
    }

    /// The zoom level in the middle of the screen; the far part of a tilted map does not count.
    private var zoom: Double {
        guard bounds.width > 0 else { return 0 }
        let m = CGPoint(x: bounds.midX, y: bounds.midY)
        let a = convert(CGPoint(x: m.x - 50, y: m.y), toCoordinateFrom: self), b = convert(CGPoint(x: m.x + 50, y: m.y), toCoordinateFrom: self)
        let metres = CLLocation(latitude: a.latitude, longitude: a.longitude).distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude)) / 100
        return metres > 0 ? log2(156_543 * max(0.05, cos(centerCoordinate.latitude * .pi / 180)) / metres) : 0
    }

    // MARK: its names

    private var naming = false
    private var nameAgain = false
    /// The squares of names looked up already, and the zoom the names on the map are for.
    private var blocks: [MapSearch.Block: [MapPlace]] = [:]
    private var nameZoom = -1.0
    private var named = Date.distantPast

    /// Puts up the names for what is on the screen, looked up beside the main thread.
    private func name() {
        guard tiles != nil, !sheets.isEmpty, bounds.width > 0 else {
            if !labels.isEmpty {
                removeAnnotations(Array(labels.values))
                labels = [:]
            }
            return
        }
        guard !naming else {
            nameAgain = true
            return
        }
        naming = true
        named = Date()
        // a ride changes the zoom a little all the time: the names stay until it is worth new ones
        let now = zoom
        if abs(now - nameZoom - 0.25) > 0.35 { nameZoom = (now * 2).rounded(.down) / 2 }
        let c = centerCoordinate, zoom = nameZoom, sheets = sheets, known = blocks
        let half = Double(max(bounds.width, bounds.height)) * 0.75 * 360 / 256 / pow(2, now)
        let b = MapSheet.Bounds(south: c.latitude - half * 0.7, west: c.longitude - half, north: c.latitude + half * 0.7, east: c.longitude + half)
        let turned = camera.pitch > 20 || abs(remainder(camera.heading, 360)) > 20
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var found: [MapSearch.Block: [MapPlace]] = [:]
            if zoom >= 5 {
                for k in MapSearch.blocks(in: b, zoom: zoom, turned: turned) { found[k] = known[k] ?? MapSearch.labels(of: k, sheets: sheets) }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                if self.sheets.elementsEqual(sheets, by: ===) {
                    if self.blocks.count > 150 { self.blocks = [:] }
                    self.blocks.merge(found) { $1 }
                }
                self.show(found.values.flatMap { $0 })
            }
        }
    }

    private func show(_ places: [MapPlace]) {
        naming = false
        defer {
            if nameAgain {
                nameAgain = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.name() }
            }
        }
        guard tiles != nil else { return }
        var new: [String: MapPlace] = [:]
        for p in places { new["\(p.kind.rawValue) \(p.name) \(p.position.latitude) \(p.position.longitude)"] = p }
        let gone = labels.filter { new[$0.key] == nil }
        removeAnnotations(Array(gone.values))
        for k in gone.keys { labels[k] = nil }
        for (k, p) in new where labels[k] == nil {
            let l = Label(p)
            labels[k] = l
            addAnnotation(l)
        }
    }

    // MARK: lines and marks

    func show(_ contents: MapContents) {
        let keys = Set(contents.lines.map(\.key))
        for (k, lines) in overlayKeys where !keys.contains(k) {
            removeOverlays(lines)
            for l in lines { styles[ObjectIdentifier(l)] = nil }
            overlayKeys[k] = nil
        }
        for line in contents.lines where overlayKeys[line.key] == nil {
            let p = line.polyline, n = p.pointCount
            var parts: [MKPolyline] = []
            if line.edged {
                let edge = MKPolyline(points: p.points(), count: n)
                styles[ObjectIdentifier(edge)] = (UIColor.black.withAlphaComponent(0.7), line.width + 4)
                parts.append(edge)
            }
            let own = MKPolyline(points: p.points(), count: n)
            styles[ObjectIdentifier(own)] = (line.colour, line.width)
            parts.append(own)
            overlayKeys[line.key] = parts
            addOverlays(parts, level: .aboveLabels)
        }
        var new: [String: MapContents.Mark] = [:]
        for m in contents.marks { new[m.key] = m }
        let gone = marks.filter { new[$0.key] == nil }
        removeAnnotations(Array(gone.values))
        for k in gone.keys { marks[k] = nil }
        for (k, m) in new {
            if let old = marks[k] {
                if old.coordinate.latitude != m.at.latitude || old.coordinate.longitude != m.at.longitude { old.coordinate = m.at }
                old.mark = m
                view(for: old)?.image = m.image
            } else {
                let a = Mark(m)
                marks[k] = a
                addAnnotation(a)
            }
        }
    }

    // MARK: the rider

    /// Each fix moves the motorcycle, and shows how fast it goes where that is wanted.
    func follow(_ nav: NavEngine) {
        guard fixes == nil else { return }
        if let here = nav.location { place(here, nav.course, riding: false) }
        fixes = nav.fixes.receive(on: DispatchQueue.main).sink { [weak self, weak nav] fix in
            guard let self, let nav else { return }
            let riding = nav.phase == .navigating || nav.phase == .free
            self.place(fix, nav.course, riding: riding)
            if self.showsSpeed { self.tell(speed: riding ? nav.speedKmh : nil, limit: riding ? nav.limit : nil, next: riding ? nav.limitAhead : nil) }
        }
    }

    private func place(_ fix: CLLocation, _ course: Double, riding: Bool) {
        self.course = course
        rider.turn(by: course - camera.heading)
        if let spot {
            // in step with the camera, which takes as long
            UIView.animate(withDuration: riding ? 1 : 0.3, delay: 0, options: [.curveLinear, .allowUserInteraction, .beginFromCurrentState]) {
                spot.coordinate = fix.coordinate
            }
        } else {
            let new = Spot(fix.coordinate)
            spot = new
            addAnnotation(new)
        }
        if staysWithRider && !riding { centreOnRider(animated: true) }
    }

    private func centreOnRider(animated: Bool) {
        guard let c = spot?.coordinate else { return }
        // from far away it comes near, else the rider's zoom stays
        if zoom < 9 {
            setRegion(MKCoordinateRegion(center: c, latitudinalMeters: 5000, longitudinalMeters: 5000), animated: animated)
        } else {
            setCenter(c, animated: animated)
        }
    }

    func tell(speed kmh: Int?, limit: Int?, next: LimitAhead?) {
        speed = (kmh, limit, next)
        if showsSpeed { rider.tell(speed, dark: dark) }
    }

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        if annotation is Spot {
            rider.annotation = annotation
            rider.turn(by: course - camera.heading)
            if showsSpeed { rider.tell(speed, dark: dark) }
            return rider
        }
        if let a = annotation as? Mark {
            let v = dequeueReusableAnnotationView(withIdentifier: "mark") ?? MKAnnotationView(annotation: a, reuseIdentifier: "mark")
            v.annotation = a
            v.image = a.mark.image
            v.displayPriority = .required
            v.zPriority = .max
            v.isEnabled = a.mark.action != nil
            v.isAccessibilityElement = true
            v.accessibilityLabel = a.mark.label
            return v
        }
        if let a = annotation as? Label {
            let v = dequeueReusableAnnotationView(withIdentifier: "label") ?? MKAnnotationView(annotation: a, reuseIdentifier: "label")
            v.annotation = a
            v.image = MapArt.label(a.place, dark: dark)
            // `MapSearch` has kept them apart: MapKit would hide others with each move
            v.collisionMode = .none
            v.displayPriority = .required
            v.zPriority = .min
            v.isEnabled = chosePlace != nil && a.place.kind != .roadNumber
            v.isAccessibilityElement = true
            v.accessibilityLabel = a.place.name.isEmpty ? PlaceKinds.name(a.place.kind) : a.place.name
            return v
        }
        return nil
    }

    func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
        guard let a = view.annotation else { return }
        deselectAnnotation(a, animated: false)
        if let m = a as? Mark { m.mark.action?() } else if let l = a as? Label { chosePlace?(l.place) }
    }

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        if let t = overlay as? MapTiles { return MapTilesRenderer(t) }
        guard let line = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
        let r = MKPolylineRenderer(polyline: line), style = styles[ObjectIdentifier(line)]
        r.strokeColor = style?.colour
        r.lineWidth = style?.width ?? 6
        r.lineCap = .round
        r.lineJoin = .round
        return r
    }

    // MARK: moving

    func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
        rider.turn(by: course - camera.heading)
        moved?(centerCoordinate)
        // names come in while the map is still moving
        if !naming && tiles != nil && Date().timeIntervalSince(named) > 0.25 { name() }
    }

    func mapView(_ mapView: MKMapView, didAdd views: [MKAnnotationView]) {
        for v in views where v.annotation is Label {
            v.alpha = 0
            UIView.animate(withDuration: 0.2, delay: 0, options: .allowUserInteraction) { v.alpha = 1 }
        }
    }

    func mapView(_ mapView: MKMapView, regionWillChangeAnimated animated: Bool) {
        // MapKit's own recognizers sit on its first view
        let byHand = subviews.first?.gestureRecognizers?.contains { $0.state == .began || $0.state == .changed || $0.state == .ended } ?? false
        if byHand {
            staysWithRider = false
            shown = nil
            movedByHand?()
        }
    }

    func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) { dress(anew: false) }

    override func layoutSubviews() {
        let was = laidOut
        super.layoutSubviews()
        if bounds.width > 0 && !was {
            laidOut = true
            waiting.forEach { $0() }
            waiting = []
            dress(anew: false)
        }
    }

    private var laidOut = false
    /// Before its first layout a map takes no camera.
    private var waiting: [() -> Void] = []

    private func whenReady(_ action: @escaping () -> Void) { if laidOut { action() } else { waiting.append(action) } }

    /// The next look while riding, reached as the next fix comes.
    func ride(_ v: (center: CLLocationCoordinate2D, metres: Double, heading: Double, pitch: Double), animated: Bool = true) {
        whenReady { [self] in
            staysWithRider = true
            leading = true
            course = v.heading
            let to = MKMapCamera(lookingAtCenter: v.center, fromDistance: v.metres, pitch: v.pitch, heading: v.heading)
            guard animated else { return camera = to }
            UIView.animate(withDuration: 1, delay: 0, options: [.curveLinear, .allowUserInteraction, .beginFromCurrentState]) { self.camera = to }
        }
    }

    /// The edges under cards: the route, the rider and Apple's note stay out of them.
    func keepClear(_ edges: UIEdgeInsets) {
        insetsLayoutMarginsFromSafeArea = false
        guard edges != layoutMargins else { return }
        layoutMargins = edges
        guard laidOut else { return }
        if let shown { show(shown, animated: false) } else if staysWithRider && !leading { centreOnRider(animated: false) }
    }

    func show(_ rect: MKMapRect, animated: Bool) {
        whenReady { [self] in
            staysWithRider = false
            leading = false
            shown = rect
            let flat = MKMapCamera(lookingAtCenter: camera.centerCoordinate, fromDistance: camera.centerCoordinateDistance, pitch: 0, heading: 0)
            camera = flat
            setVisibleMapRect(rect, edgePadding: UIEdgeInsets(top: 48, left: 32, bottom: 32, right: 32), animated: animated)
        }
    }

    func showRider(animated: Bool) {
        whenReady { [self] in
            staysWithRider = true
            leading = false
            centreOnRider(animated: animated)
        }
    }

    /// Moved by the buttons of a car: the rider is left where it is.
    func leaveRider() { staysWithRider = false }

    func northUp() {
        let c = camera.copy() as? MKMapCamera ?? camera
        c.heading = 0
        c.pitch = 0
        setCamera(c, animated: true)
    }

    // MARK: fingers

    @objc private func tap(_ g: UITapGestureRecognizer) {
        tapped?(convert(g.location(in: self), toCoordinateFrom: self))
    }

    @objc private func press(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began else { return }
        pressed?(convert(g.location(in: self), toCoordinateFrom: self))
    }

    /// A mark takes its taps itself.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var v = touch.view
        while let view = v, view !== self {
            if let a = view as? MKAnnotationView { return !a.isEnabled || a === rider }
            v = view.superview
        }
        return true
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

/// The dot with its nose the way it rides, turned on its own; what stands beside it stays upright.
private final class RiderView: MKAnnotationView {
    private let dot = UIImageView(image: UIImage(named: "RiderMarker"))
    private let speed = UIImageView(), limit = UIImageView(), coming = UIImageView()

    init() {
        super.init(annotation: nil, reuseIdentifier: nil)
        bounds = CGRect(x: 0, y: 0, width: 44, height: 44)
        dot.frame = bounds
        dot.contentMode = .scaleAspectFit
        for v in [dot, speed, limit, coming] { addSubview(v) }
        displayPriority = .required
        zPriority = .max
        isEnabled = false
        canShowCallout = false
        accessibilityLabel = String(localized: "Your position")
    }

    required init?(coder: NSCoder) { fatalError("made in code") }

    var scale: CGFloat = 1 {
        didSet {
            // the middle stays on the place; a turned view takes no frame
            bounds = CGRect(x: 0, y: 0, width: 44 * scale, height: 44 * scale)
            dot.bounds = bounds
            dot.center = CGPoint(x: bounds.midX, y: bounds.midY)
        }
    }

    func turn(by degrees: Double) { dot.transform = CGAffineTransform(rotationAngle: degrees * .pi / 180) }

    func tell(_ s: (kmh: Int?, limit: Int?, next: LimitAhead?), dark: Bool) {
        let tooFast = s.kmh.flatMap { v in s.limit.map { v > $0 + LimitAhead.tolerance } } ?? false
        // one on each side: the road runs up and down between them, and both fit on a small screen
        func place(_ v: UIImageView, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) {
            v.frame = CGRect(x: x * scale, y: y * scale, width: width * scale, height: height * scale)
        }
        speed.image = s.kmh.map { MapArt.speed($0, tooFast: tooFast, dark: dark, scale: scale) }
        place(speed, x: -50, y: 1, width: 46, height: 42)
        limit.image = s.limit.map { MapArt.limit($0, size: 42 * scale) }
        place(limit, x: 48, y: 1, width: 42, height: 42)
        coming.image = s.next.map { MapArt.limit($0.kmh, size: 28 * scale) }
        place(coming, x: 55, y: -30, width: 28, height: 28)
        coming.alpha = 0.85
    }
}

// MARK: - SwiftUI

/// Moves a map from outside its view.
final class MapControl: ObservableObject {
    fileprivate weak var map: RideMapView? {
        didSet { if let map { waiting.forEach { $0(map) }; waiting = [] } }
    }
    private var waiting: [(RideMapView) -> Void] = []

    private func tell(_ action: @escaping (RideMapView) -> Void) { if let map { action(map) } else { waiting.append(action) } }

    func ride(_ v: (center: CLLocationCoordinate2D, metres: Double, heading: Double, pitch: Double), animated: Bool = true) { tell { $0.ride(v, animated: animated) } }
    func show(_ rect: MKMapRect, animated: Bool = true) { tell { $0.show(rect, animated: animated) } }
    func showRider(animated: Bool = true) { tell { $0.showRider(animated: animated) } }
    func northUp() { tell { $0.northUp() } }
}

/// The map in SwiftUI.
struct KawaMap: UIViewRepresentable {
    @EnvironmentObject private var maps: OfflineMaps
    @EnvironmentObject private var nav: NavEngine
    let control: MapControl
    var contents = MapContents()
    /// Not for a ride that is over.
    var showsRider = true
    /// What lies over the map at its edges.
    var covered: EdgeInsets?
    var tapped: ((CLLocationCoordinate2D) -> Void)?
    var pressed: ((CLLocationCoordinate2D) -> Void)?
    var chosePlace: ((MapPlace) -> Void)?
    var movedByHand: (() -> Void)?
    var moved: ((CLLocationCoordinate2D) -> Void)?

    func makeUIView(context: Context) -> RideMapView {
        let map = RideMapView()
        if showsRider { map.follow(nav) }
        update(map)
        DispatchQueue.main.async { control.map = map }
        return map
    }

    func updateUIView(_ map: RideMapView, context: Context) { update(map) }

    private func update(_ map: RideMapView) {
        map.tapped = tapped
        map.pressed = pressed
        map.chosePlace = chosePlace
        map.movedByHand = movedByHand
        map.moved = moved
        map.use(maps.painter, maps.sheets, look: maps.look, consent: nav.consent)
        map.show(contents)
        if let c = covered { map.keepClear(UIEdgeInsets(top: c.top, left: c.leading, bottom: c.bottom, right: c.trailing)) }
    }
}

/// Who made the map: OpenStreetMap asks for it to be named on it.
struct MapCredit: View {
    @EnvironmentObject private var maps: OfflineMaps

    var body: some View {
        if maps.look == .own && !maps.sheets.isEmpty {
            Text(verbatim: "© OpenStreetMap").font(.system(size: 9)).foregroundStyle(Theme.inkSecondary)
                .padding(.horizontal, 5).padding(.vertical, 1).background(Theme.bg.opacity(0.6), in: Capsule())
                .allowsHitTesting(false)
        }
    }
}
