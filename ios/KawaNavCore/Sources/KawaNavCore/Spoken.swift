import Foundation

/// A maneuver as it is said: what to do, and onto which road. The road is only said the first time.
public struct Spoken: Codable, Equatable {
    /// "Turn right".
    public let action: String
    /// " onto High Street", empty without a name.
    public let onto: String

    public init(action: String, onto: String = "") {
        self.action = action
        self.onto = onto
    }

    public var whole: String { action + onto }

    /// The service's own sentence, or ours.
    public init(_ m: Maneuver) { self = m.spoken ?? Spoken(action: m.instruction) }

    /// The phrase going on after "In 300 metres": small first letter, except German nouns, which get their article.
    public static func afterWords(_ s: String, german: Bool) -> String {
        if german {
            if s.hasPrefix("Auffahrt") || s.hasPrefix("Ausfahrt") { return "die " + s }
            if s.hasPrefix("Kurve") || s.hasPrefix("Kehre") || s.hasPrefix("Ziel") { return s }
        }
        return s.prefix(1).lowercased() + s.dropFirst()
    }

    /// Road names as a German says them: " auf die Mittenwalder Straße", " auf den Alten Weg", " auf die B 11".
    /// A port of `NavText.germanOnto`.
    public static func germanOnto(_ road: String) -> String {
        guard !road.isEmpty else { return "" }
        var words = road.split(separator: " ").map(String.init)
        // the numbers of roads: "B 11", "A95", "St 2062"
        let letters = road.prefix { $0.isLetter }, rest = road.dropFirst(letters.count).trimmingCharacters(in: .whitespaces)
        if let d = rest.first, d.isNumber {
            switch letters {
            case "A", "B", "E", "S", "N": return " auf die \(letters) \(rest)"
            case "St": return " auf die Staatsstraße \(rest)"
            case "L": return " auf die Landesstraße \(rest)"
            case "K": return " auf die Kreisstraße \(rest)"
            default: return " auf \(road)"
            }
        }
        // "Am Bahnhof" is a place already
        if ["Am", "An", "Im", "In", "Auf", "Zum", "Zur", "Beim", "Bei", "Hinter", "Unter", "Vor", "Hinterm", "Unterm"].contains(words[0]) && words.count > 1 {
            return ", " + road
        }
        var last = words[words.count - 1]
        for (short, long) in [("str.", "straße"), ("Str.", "Straße")] where last.hasSuffix(short) { last = last.dropLast(4) + long }
        words[words.count - 1] = last
        let end = last.lowercased()
        if ["straße", "strasse", "gasse", "allee", "chaussee", "brücke", "promenade", "zeile", "steige"].contains(where: end.hasSuffix) {
            return " auf die " + words.joined(separator: " ")
        }
        if ["weg", "platz", "ring", "damm", "steig", "graben", "markt", "pfad", "wall", "bogen"].contains(where: end.hasSuffix) {
            if words.count > 1, adjectives.contains(words[0]) { words[0] = words[0].dropLast() + "n" }
            return " auf den " + words.joined(separator: " ")
        }
        return " auf " + words.joined(separator: " ")
    }

    private static let adjectives: Set<String> = ["Alter", "Neuer", "Langer", "Kurzer", "Grüner", "Großer", "Kleiner", "Oberer", "Unterer",
                                                  "Mittlerer", "Hoher", "Breiter", "Schmaler", "Äußerer", "Innerer", "Tiefer", "Roter", "Weißer"]
}
