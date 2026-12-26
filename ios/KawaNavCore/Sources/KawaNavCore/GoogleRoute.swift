import Foundation

/// Google Maps' links: the stops of a shared route or place, and a link made of a route. Such a link holds the
/// places only, not the line: whoever opens it plans the way between them anew. The same as the Android
/// app's `GoogleRoute.java` and `SharedPlace.java`, with the same tests.
public enum GoogleRoute {

    /// A stop of a link. Without a place and a name it is the rider's position.
    public struct Stop: Equatable {
        /// Nil when the link has only the name.
        public var at: Coordinate?
        public var name: String
        /// The line was pulled here on Google's map: no stop, only the way.
        public var isShaping = false

        public var isPosition: Bool { at == nil && name.isEmpty }
    }

    /// Google Maps takes this many places between the start and the destination.
    static let mostBetween = 9
    /// Points are added to keep Google on the route's roads, but none closer together than this.
    private static let apartM = 5000.0

    // MARK: reading

    /// The first web link in a pasted text.
    public static func link(in text: String) -> String? {
        text.components(separatedBy: .whitespacesAndNewlines).first { $0.lowercased().hasPrefix("https://") }
    }

    /// Google's short links name no place: only where they forward to does. No other link is opened.
    public static func isShort(_ link: String) -> Bool {
        guard link.lowercased().hasPrefix("https://"), let p = parts(link) else { return false }
        return p.host == "maps.app.goo.gl" || p.host == "goo.gl" && p.path.hasPrefix("maps/")
    }

    /// The start, the stops and the destination of a link with directions; nil when it is none.
    public static func stops(_ link: String) -> [Stop]? {
        guard let p = parts(link) else { return nil }
        // Google asks for its cookies first and names the link to go on to
        if p.host.hasPrefix("consent.google.") { return param(p.query, "continue").flatMap(stops) }
        guard isGoogle(p.host) else { return nil }
        var out: [Stop] = []
        if let to = param(p.query, "destination") {
            out.append(place(param(p.query, "origin") ?? ""))
            for w in (param(p.query, "waypoints") ?? "").split(separator: "|") where !w.allSatisfy(\.isWhitespace) {
                out.append(place(w.hasPrefix("via:") ? String(w.dropFirst(4)) : String(w)))
            }
            out.append(place(to))
        } else if let to = param(p.query, "daddr") {
            out.append(place(param(p.query, "saddr") ?? ""))
            out += to.components(separatedBy: " to:").map(place)
            // where they are, one entry for each: what Google's app shares
            let known = (param(p.query, "geocode") ?? "").components(separatedBy: ";")
            if known.count == out.count {
                for i in out.indices where !out[i].isPosition { out[i].at = geocode(known[i]) ?? out[i].at }
            }
        } else if p.path.hasPrefix("maps/dir/") {
            out = read(String(p.path.dropFirst("maps/dir/".count)))
        }
        guard out.filter({ !$0.isShaping }).count >= 2, let last = out.last, !last.isPosition else { return nil }
        return out
    }

    /// The place of a link that shows one; nil when it is none.
    public static func place(link: String) -> Stop? {
        guard let p = parts(link) else { return nil }
        if p.host.hasPrefix("consent.google.") { return param(p.query, "continue").flatMap(place(link:)) }
        guard isGoogle(p.host), !p.path.hasPrefix("maps/dir/") else { return nil }
        var name = "", at: Coordinate?
        let path = p.path.components(separatedBy: "/")
        if path.count > 2, path[0] == "maps", path[1] == "place" || path[1] == "search" {
            let s = place(decode(path[2]))
            (name, at) = (s.name, s.at)
        }
        // the place itself, where the link has it: the map's middle (@) can lie elsewhere
        if let data = path.first(where: { $0.hasPrefix("data=") }) {
            let all = decode(String(data.dropFirst(5))).components(separatedBy: "!")
            if let lat = all.last(where: { $0.hasPrefix("3d") }), let lon = all.last(where: { $0.hasPrefix("4d") }) {
                at = valid(Double(lat.dropFirst(2)), Double(lon.dropFirst(2))) ?? at
            }
        }
        if at == nil && name.isEmpty {
            for key in ["q", "query", "ll"] {
                guard let v = param(p.query, key) else { continue }
                let s = place(v)
                (name, at) = (s.name, s.at)
                break
            }
        }
        if at == nil && name.isEmpty, let middle = path.first(where: { $0.hasPrefix("@") }) {
            let n = middle.dropFirst().components(separatedBy: ",")
            if n.count >= 2 { at = valid(Double(n[0]), Double(n[1])) }
        }
        return at == nil && name.isEmpty ? nil : Stop(at: at, name: name)
    }

    /// `Start/Stop/Destination/@47.1,9.5,12z/data=!4m…`: the names, and in the data where they are.
    private static func read(_ path: String) -> [Stop] {
        var names: [String] = [], blocks: [Node] = []
        for part in path.components(separatedBy: "/") {
            if part.hasPrefix("data=") {
                for a in Node.read(decode(String(part.dropFirst(5)))) where a.id == 4 {
                    for b in a.children where b.id == 4 { blocks += b.children.filter { $0.id == 1 && $0.type == "m" } }
                }
                break
            }
            if !part.hasPrefix("@") { names.append(part) }
        }
        // a slash at the end is no stop
        while names.count > max(2, blocks.count), names.last == "" { names.removeLast() }
        var out: [Stop] = []
        for (i, name) in names.enumerated() {
            let block = blocks.count == names.count ? blocks[i] : nil
            var s = place(decode(name))
            if block?.child(4, "e") != nil { s = Stop(name: "") } // "my position"
            else if let at = block?.place(2) { s.at = at }
            out.append(s)
            for v in block?.children ?? [] where v.id == 3 && v.type == "m" {
                if let via = v.place(1) { out.append(Stop(at: via, name: "", isShaping: true)) }
            }
        }
        return out
    }

    private static func isGoogle(_ host: String) -> Bool {
        host.range(of: #"^(www\.|maps\.)?google\.(com|[a-z]{2,3}|com?\.[a-z]{2})$"#, options: .regularExpression) != nil
    }

    private static func place(_ text: String) -> Stop {
        let t = text.trimmingCharacters(in: .whitespaces)
        let pair = t.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        if pair.count == 2, let at = valid(Double(pair[0]), Double(pair[1])) { return Stop(at: at, name: "") }
        let mine = ["my location", "your location", "current location", "mein standort", "dein standort", "aktueller standort"]
        return Stop(name: mine.contains(t.lowercased()) ? "" : t)
    }

    /// Google's code for a place: latitude and longitude in millionths, each after its tag, then more.
    private static func geocode(_ code: String) -> Coordinate? {
        var s = code.trimmingCharacters(in: CharacterSet(charactersIn: "= ")).replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        s += String(repeating: "=", count: (4 - s.count % 4) % 4)
        guard let data = Data(base64Encoded: s), data.count >= 10 else { return nil }
        let b = [UInt8](data)
        guard b[0] == 0x15, b[5] == 0x1d else { return nil }
        func number(_ i: Int) -> Double {
            Double(Int32(bitPattern: UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24)) / 1e6
        }
        return valid(number(1), number(6))
    }

    private static func valid(_ lat: Double?, _ lon: Double?) -> Coordinate? {
        guard let lat, let lon, abs(lat) <= 90, abs(lon) <= 180 else { return nil }
        return Coordinate(latitude: lat, longitude: lon)
    }

    /// The host, the path without its first slash, the query. By hand: names in a path may hold an encoded slash.
    private static func parts(_ link: String) -> (host: String, path: String, query: String)? {
        guard let s = link.range(of: "://") else { return nil }
        let rest = link[s.upperBound...].prefix { $0 != "#" }
        let left = rest.prefix { $0 != "?" }, host = left.prefix { $0 != "/" }
        return (host.lowercased(), String(left.dropFirst(host.count + 1)), String(rest.dropFirst(left.count + 1)))
    }

    private static func param(_ query: String, _ key: String) -> String? {
        for part in query.split(separator: "&") where part.hasPrefix(key + "=") { return decode(String(part.dropFirst(key.count + 1))) }
        return nil
    }

    private static func decode(_ s: String) -> String {
        let t = s.replacingOccurrences(of: "+", with: " ")
        return t.removingPercentEncoding ?? t
    }

    /// One entry of the link's data: `!2m2` holds the next two, `!1d9.52` is a number.
    private struct Node {
        let id: Int
        let type: Character
        let value: String
        var children: [Node] = []

        static func read(_ data: String) -> [Node] {
            let all = data.components(separatedBy: "!").compactMap { t -> Node? in
                let digits = t.prefix(6).prefix { $0.isASCII && $0.isNumber }
                guard let id = Int(digits), let type = t.dropFirst(digits.count).first else { return nil }
                return Node(id: id, type: type, value: String(t.dropFirst(digits.count + 1)))
            }
            return tree(all[...])
        }

        private static func tree(_ all: ArraySlice<Node>) -> [Node] {
            var out: [Node] = [], i = all.startIndex
            while i < all.endIndex {
                var n = all[i]
                i += 1
                if n.type == "m", let count = Int(n.value), count > 0 {
                    let end = min(all.endIndex, i + min(count, all.count))
                    n.children = tree(all[i..<end])
                    i = end
                }
                out.append(n)
            }
            return out
        }

        func child(_ id: Int, _ type: Character) -> Node? { children.first { $0.id == id && $0.type == type } }

        /// The place in child `id`: its longitude, then its latitude.
        func place(_ id: Int) -> Coordinate? {
            guard let p = child(id, "m"), let lon = p.child(1, "d"), let lat = p.child(2, "d") else { return nil }
            return GoogleRoute.valid(Double(lat.value), Double(lon.value))
        }
    }

    // MARK: making

    /// A link that opens the route in Google Maps: its stops, and between them points of the line, so that
    /// Google's own planning keeps to it as far as `mostBetween` points can do that.
    public static func link(line: [Coordinate], stops: [Coordinate] = []) -> URL? {
        guard let first = line.first, let last = line.last, line.count > 1 else { return nil }
        let ruler = Ruler(line), length = ruler.length
        func pair(_ c: Coordinate) -> String {
            String(format: "%.6f%%2C%.6f", locale: Locale(identifier: "en_US_POSIX"), c.latitude, c.longitude)
        }
        var s = "https://www.google.com/maps/dir/?api=1&travelmode=driving&origin=\(pair(first))&destination=\(pair(last))"
        let between = between(stops.map { ruler.nearest($0, from: 0).along }, length: length)
        if !between.isEmpty { s += "&waypoints=" + between.map { pair(ruler.point($0)) }.joined(separator: "%7C") }
        return URL(string: s)
    }

    /// Where the points between the start and the end lie, metres along the route: the stops, then halfway in
    /// the widest gaps.
    static func between(_ stops: [Double], length: Double) -> [Double] {
        var l = stops.sorted()
        while l.count > mostBetween { l.remove(at: l.count / 2) }
        while l.count < mostBetween {
            let ends = [0] + l + [length]
            var widest = 0.0, at = 0
            for i in 1..<ends.count where ends[i] - ends[i - 1] > widest + 1 { (widest, at) = (ends[i] - ends[i - 1], i - 1) }
            if widest < 2 * apartM { break }
            l.insert(ends[at] + widest / 2, at: at)
        }
        return l
    }
}
