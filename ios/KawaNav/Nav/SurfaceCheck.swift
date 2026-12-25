import Foundation
import KawaNavCore

/// What is known about the surface of the route shown.
enum SurfaceState: Equatable {
    case checking, failed
    /// The parts that are not paved, none when all is.
    case known([Surface.Stretch])
}

/// Asks the OpenStreetMap community's Overpass server which parts of a route are not paved. The route goes
/// there, so it is off until the rider switches it on, where it says so.
enum SurfaceCheck {
    static let key = "surfaceCheck"
    static var wanted: Bool { UserDefaults.standard.bool(forKey: key) }

    static func metres(_ s: [Surface.Stretch]) -> Double { s.reduce(0) { $0 + $1.length } }

    /// Nil when the server gave no answer.
    static func stretches(of line: LineRoute) async -> [Surface.Stretch]? {
        guard let url = URL(string: "https://overpass-api.de/api/interpreter") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 40)
        request.httpMethod = "POST"
        request.setValue("KawaNav", forHTTPHeaderField: "User-Agent")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let query = Surface.query(line).addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        request.httpBody = Data("data=\(query)".utf8)
        guard let (data, response) = try? await URLSession(configuration: .ephemeral).data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, let roads = Surface.roads(in: data) else { return nil }
        return Surface.stretches(of: line, on: roads)
    }
}
