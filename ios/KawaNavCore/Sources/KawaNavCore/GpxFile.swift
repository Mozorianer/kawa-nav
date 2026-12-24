import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// What a GPX file from a route planner (Kurviger, Calimoto, KawaNav for Android…) holds: the line to
/// ride, or only places to ride through.
public struct GpxFile: Equatable {
    public enum Content: Equatable {
        /// The road itself, point by point.
        case line([Coordinate])
        /// A few places; the roads between them are for the router to find.
        case places([Coordinate])
    }

    /// A route with more points than this is a line, not a list of places (as on Android).
    static let maxPlaces = 25

    public let name: String
    public let content: Content

    /// Nil when the file is no GPX or has fewer than two points. A track is the exact line and is
    /// preferred to the route points many planners put next to it.
    public init?(_ data: Data, fallbackName: String) {
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        // a file cut off at its end still has its beginning, but one that is no GPX has nothing
        guard parser.parse() || reader.isGpx else { return nil }
        let track = GpxFile.clean(reader.track), route = GpxFile.clean(reader.route)
        if track.count >= 2 {
            content = .line(track)
        } else if route.count > GpxFile.maxPlaces {
            content = .line(route)
        } else if route.count >= 2 {
            content = .places(route)
        } else {
            return nil
        }
        let name = [reader.trackName, reader.routeName, reader.fileName].first { !$0.isEmpty }
        self.name = name ?? fallbackName
    }

    private static func clean(_ points: [Coordinate]) -> [Coordinate] {
        var out: [Coordinate] = []
        for p in points where out.last != p { out.append(p) }
        return out
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var isGpx = false
        var track: [Coordinate] = [], route: [Coordinate] = []
        var trackName = "", routeName = "", fileName = ""
        private var open: [String] = []
        private var text = ""

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            let name = Reader.local(element)
            if name == "gpx" { isGpx = true }
            open.append(name)
            text = ""
            guard isGpx, name == "trkpt" || name == "rtept",
                  let lat = attributes["lat"].flatMap(Double.init), let lon = attributes["lon"].flatMap(Double.init),
                  abs(lat) <= 90, abs(lon) <= 180 else { return }
            let c = Coordinate(latitude: lat, longitude: lon)
            if name == "trkpt" { track.append(c) } else { route.append(c) }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            let name = Reader.local(element)
            open.removeLast()
            guard name == "name" else { return }
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch open.last {
            case "trk" where trackName.isEmpty: trackName = value
            case "rte" where routeName.isEmpty: routeName = value
            case "metadata", "gpx": if fileName.isEmpty { fileName = value }
            default: break
            }
        }

        private static func local(_ s: String) -> String {
            s.split(separator: ":").last.map(String.init) ?? s
        }
    }
}
