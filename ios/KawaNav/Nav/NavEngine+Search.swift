import CoreLocation
import Foundation
import KawaNavCore
import MapKit

/// A place a search found.
struct PlaceHit: Identifiable, Equatable {
    let place: SavedPlace
    /// What it is, as a symbol.
    let symbol: String
    var id: String { place.id }
}

extension SavedPlace {
    /// A place of the offline map; one without a name is called what it is.
    init(_ p: MapPlace) {
        self.init(name: p.name.isEmpty ? PlaceKinds.name(p.kind) : p.name, detail: p.detail,
                  latitude: p.position.latitude, longitude: p.position.longitude)
    }

    init(_ item: MKMapItem) {
        let mark = item.placemark
        self.init(name: item.name ?? mark.title ?? "", detail: mark.title ?? "", latitude: mark.coordinate.latitude,
                  longitude: mark.coordinate.longitude, country: mark.isoCountryCode)
    }
}

/// Finding places: in the offline maps, without a network, and at Apple where the rider agreed to it.
extension NavEngine {

    /// What the maps on the phone know.
    @MainActor
    func findOffline(_ text: String) async -> [PlaceHit] {
        let sheets = maps.sheets, near = location.map { NavEngine.core($0.coordinate) }
        guard !sheets.isEmpty else { return [] }
        let found = (try? await NavEngine.beside { MapSearch.find(text, near: near, in: sheets) }) ?? []
        return found.map { PlaceHit(place: SavedPlace($0), symbol: PlaceKinds.symbol($0.kind)) }
    }

    /// With what Apple finds behind it; before it when a house number is asked for, which only Apple knows.
    @MainActor
    func withApple(_ own: [PlaceHit], _ text: String) async -> [PlaceHit] {
        guard consent else { return own }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = text
        if let c = location?.coordinate {
            request.region = MKCoordinateRegion(center: c, latitudinalMeters: 200_000, longitudinalMeters: 200_000)
        }
        let items = (try? await MKLocalSearch(request: request).start())?.mapItems ?? []
        let theirs = items.prefix(10).map { PlaceHit(place: SavedPlace($0), symbol: "mappin.and.ellipse") }
        let first = text.contains(where: \.isNumber) || own.isEmpty ? theirs : own, second = first == own ? theirs : own
        var out = first
        for h in second where !out.contains(where: { $0.id == h.id || $0.place.name == h.place.name
            && Geo.distance(NavEngine.core($0.place.coordinate), NavEngine.core(h.place.coordinate)) < 500 }) { out.append(h) }
        return out
    }

    @MainActor
    func find(_ text: String) async -> [PlaceHit] { await withApple(findOffline(text), text) }

    /// The place at a point of the map: the road there and its town.
    @MainActor
    func place(at c: CLLocationCoordinate2D) async -> SavedPlace {
        let at = NavEngine.core(c), sheets = maps.sheets, graph = maps.graph
        if offline(at) != nil {
            let (road, town) = (try? await NavEngine.beside {
                (graph?.roadName(at: at), MapSearch.around(at, [.city, .town, .village, .hamlet], within: 15_000, in: sheets, most: 1).first?.place.name)
            }) ?? (nil, nil)
            let name = [road, town].compactMap { $0 }.first { !$0.isEmpty }
            return SavedPlace(name: name ?? String(localized: "Point on the map"), detail: name == town ? "" : town ?? "", latitude: c.latitude, longitude: c.longitude)
        }
        var mark: CLPlacemark?
        if consent { mark = try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: c.latitude, longitude: c.longitude)).first }
        return SavedPlace(name: mark?.name ?? mark?.locality ?? String(localized: "Point on the map"), detail: mark?.locality ?? "",
                          latitude: c.latitude, longitude: c.longitude, country: mark?.isoCountryCode)
    }

    /// Home by the quickest way the settings allow, from wherever the rider is: also in the middle of a ride.
    func rideHome() {
        guard let home else { return }
        switch phase {
        case .navigating:
            following = nil
            trip = nil
            resume = nil
            calculate(to: home)
        case .free: calculate(to: home, riding: true)
        default: plan(to: home)
        }
    }
}
