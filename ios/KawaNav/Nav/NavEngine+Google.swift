import Foundation
import KawaNavCore
import MapKit

/// Links of Google Maps: a shared route opens the trip form with its places, a shared place is planned to.
extension NavEngine {

    /// Google was agreed to for short links, which name no place before they are opened.
    static let googleKey = "openGoogleLinks"

    /// Reads a link out of the text. A short one is asked for once, at Google; nothing else goes there.
    func openGoogle(_ text: String) {
        guard consent, phase != .navigating else { return }
        guard let link = GoogleRoute.link(in: text) else {
            fail(String(localized: "No Google Maps link found. In Google Maps: Share, then Copy."))
            return
        }
        error = nil
        Task { @MainActor [weak self] in
            var long: String? = link
            if GoogleRoute.isShort(link) { long = await NavEngine.forward(of: link) }
            guard let self else { return }
            guard let long else {
                self.fail(String(localized: "Google did not answer. Try again with a connection."))
                return
            }
            if let stops = GoogleRoute.stops(long) {
                await self.fill(stops)
            } else if let place = GoogleRoute.place(link: long), let found = await NavEngine.find(place) {
                self.plan(to: found)
            } else {
                self.fail(String(localized: "This link holds no route and no place."))
            }
        }
    }

    /// The stops into the trip form, where the rider can change them before the trip is planned.
    @MainActor private func fill(_ all: [GoogleRoute.Stop]) async {
        var stops = all
        // points the line was only pulled to go first when there are too many
        while stops.count - 2 > RoundTrip.mostStops, let i = stops.lastIndex(where: \.isShaping) { stops.remove(at: i) }
        var places = TripPlaces(), missing: [String] = []
        for (i, stop) in stops.enumerated() where !stop.isPosition {
            guard let place = await NavEngine.find(stop) else {
                missing.append(stop.name)
                continue
            }
            if i == 0 { places.start = place }
            else if i == stops.count - 1 { places.end = place }
            else if places.stops.count < RoundTrip.mostStops, !places.stops.contains(where: { $0.id == place.id }) { places.stops.append(place) }
        }
        if !missing.isEmpty { error = String(localized: "Not found: \(missing.joined(separator: ", "))") }
        shared = places
    }

    /// The stop as a place; one that has only a name is searched for.
    @MainActor private static func find(_ stop: GoogleRoute.Stop) async -> SavedPlace? {
        if let at = stop.at {
            // Google writes the address after the name
            let parts = stop.name.split(separator: ",", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            let name = !stop.name.isEmpty ? parts[0] : stop.isShaping ? String(localized: "Point on the way") : String(format: "%.4f, %.4f", at.latitude, at.longitude)
            return SavedPlace(name: name, detail: parts.count > 1 ? parts[1] : "", latitude: at.latitude, longitude: at.longitude)
        }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = stop.name
        guard let item = try? await MKLocalSearch(request: request).start().mapItems.first else { return nil }
        let mark = item.placemark
        return SavedPlace(name: item.name ?? stop.name, detail: mark.title ?? "", latitude: mark.coordinate.latitude,
                          longitude: mark.coordinate.longitude, country: mark.isoCountryCode)
    }

    /// Where a short link leads: only its forward is read, the page behind it is not loaded.
    private static func forward(of link: String) async -> String? {
        let session = URLSession(configuration: .ephemeral, delegate: NoForward(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var next = link
        for _ in 0..<5 where GoogleRoute.isShort(next) {
            guard let url = URL(string: next) else { return nil }
            var request = URLRequest(url: url, timeoutInterval: 10)
            request.httpShouldHandleCookies = false
            guard let (_, response) = try? await session.data(for: request),
                  let to = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Location") else { return nil }
            next = to
        }
        return GoogleRoute.isShort(next) ? nil : next
    }

    private final class NoForward: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
