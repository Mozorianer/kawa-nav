import Foundation

/// Reads the maneuver out of a directions sentence, in the app's nine languages: "Turn right onto
/// Hochstraße", "Links halten auf A92", "Prenez la sortie 4 vers Starnberg". The words are those
/// Apple Maps uses (collected from real routes in each language). A street's name comes after the
/// maneuver, so the first word that names one decides.
public enum ManeuverText {
    static let left: Set<String> = ["left", "links", "linksaf", "sinistra", "gauche", "izquierda", "esquerda", "lewo", "lewej",
                                    "vänster"]
    static let right: Set<String> = ["right", "rechts", "rechtsaf", "destra", "droite", "derecha", "direita", "prawo", "prawej",
                                     "höger"]
    static let onward: Set<String> = ["continue", "straight", "weiter", "geradeaus", "continua", "continuez", "continúa", "verder",
                                      "rechtdoor", "kontynuuj", "fortsätt"]
    static let uTurn: Set<String> = ["u-turn", "wenden", "inversione", "demi-tour", "cambio", "keer", "retorno", "zawróć", "u-sväng"]
    static let keep: Set<String> = ["keep", "halten", "tieni", "restez", "mantente", "houd", "mantenha", "mantenha-se", "trzymaj", "håll"]
    static let slight: Set<String> = ["slight", "halb", "leggermente", "légèrement", "abierta", "flauwe", "suave", "lekko", "svagt"]
    static let sharp: Set<String> = ["sharp", "scharf"]
    static let exit: Set<String> = ["exit", "ausfahrt", "uscita", "sortie", "salida", "afslag", "saída", "zjazd", "zjazdu", "zjazdem",
                                    "avfart", "avfarten"]

    /// The dash's turn id for the sentence, nil when it names no maneuver this table knows. `angle` is
    /// the change of course there (positive to the right): it tells a sharp turn from a normal one.
    public static func turn(in sentence: String, angle: Double, leftHandTraffic: Bool = false) -> Int? {
        if let exit = RoundaboutText.exit(in: sentence) {
            // driven anticlockwise where traffic keeps right, clockwise where it keeps left
            return (leftHandTraffic ? 17 : 29) + exit
        }
        let words = words(sentence)
        for (i, word) in words.enumerated() {
            if uTurn.contains(word) { return leftHandTraffic ? 8 : 7 }
            if onward.contains(word) { return abs(angle) < 55 ? 0 : nil }
            if exit.contains(word) {
                // "Take exit 4": off to the side the slow lane is on, unless the sentence says otherwise
                let rest = words[(i + 1)...].prefix(4)
                let toLeft = rest.contains(where: left.contains) || (leftHandTraffic && !rest.contains(where: right.contains))
                return toLeft ? 14 : 15
            }
            let isLeft = left.contains(word)
            guard isLeft || right.contains(word) else { continue }
            let near = words[...min(i + 1, words.count - 1)] // "Keep left", "Links halten"
            if near.contains(where: keep.contains) { return isLeft ? 9 : 10 }
            if near.contains(where: slight.contains) { return isLeft ? 5 : 6 }
            let sharpBend = near.contains(where: sharp.contains) || (isLeft ? -angle : angle) >= 125
            return sharpBend ? (isLeft ? 3 : 4) : (isLeft ? 1 : 2)
        }
        return nil
    }

    /// "stay on", "um auf der B 11 zu bleiben".
    static let stay: Set<String> = ["stay", "remain", "bleiben", "rimanere", "rester", "permanecer", "blijven", "pozostać", "stanna"]

    /// The service's sentence only says that the road goes on: straight, or round a slight bend of itself.
    static func isNothingToDo(_ sentence: String, turn: Int, angle: Double) -> Bool {
        turn == 0 || (turn <= 10 && abs(angle) < 40 && words(sentence).contains(where: stay.contains))
    }

    static func words(_ sentence: String) -> [String] {
        sentence.lowercased().split { !($0.isLetter || $0.isNumber || $0 == "-") }.map(String.init)
    }
}

/// Reads a roundabout's exit number out of a directions sentence, in the app's nine languages:
/// "At the roundabout, take the second exit" → 2. Nil when the sentence names no roundabout or no
/// exit ("At the roundabout, turn left").
public enum RoundaboutText {
    static let roundabout = ["roundabout", "traffic circle", "rotary", "kreisverkehr", "kreisel", "rotatoria", "rotonda",
                             "rond-point", "giratoire", "glorieta", "rotonde", "rotunda", "rotatória", "rondo", "rondzie",
                             "rondell", "cirkulationsplats"]

    /// The beginnings of the ordinals per exit number, 1...8: en, de, it, fr, es, nl, pt, pl, sv.
    static let ordinals: [[String]] = [
        ["first", "1st", "erste", "prima", "premi", "primera", "eerste", "primeira", "pierwsz", "första"],
        ["second", "2nd", "zweite", "seconda", "deuxième", "segunda", "tweede", "drug", "andra"],
        ["third", "3rd", "dritte", "terza", "troisième", "tercera", "derde", "terceira", "trzeci", "tredje"],
        ["fourth", "4th", "vierte", "quarta", "quatrième", "cuarta", "vierde", "czwart", "fjärde"],
        ["fifth", "5th", "fünfte", "quinta", "cinquième", "vijfde", "piąt", "femte"],
        ["sixth", "6th", "sechste", "sesta", "sixième", "sexta", "zesde", "szóst", "sjätte"],
        ["seventh", "7th", "siebte", "settima", "septième", "séptima", "zevende", "sétima", "siódm", "sjunde"],
        ["eighth", "8th", "achte", "ottava", "huitième", "octava", "achtste", "oitava", "ósm", "åttonde"],
    ]

    public static func exit(in sentence: String) -> Int? {
        let s = sentence.lowercased()
        guard roundabout.contains(where: { s.contains($0) }) else { return nil }
        let words = ManeuverText.words(sentence)
        // no exit, no number: "At the roundabout, continue onto Route 6"
        guard let exitAt = words.firstIndex(where: ManeuverText.exit.contains) else { return nil }
        // the first ordinal counts: "take the third exit onto First Avenue"
        for word in words {
            if let i = ordinals.firstIndex(where: { $0.contains { word.hasPrefix($0) } }) { return i + 1 }
        }
        // "take exit 3", "3. Ausfahrt", "3e afslag": the number next to the exit
        for i in [exitAt + 1, exitAt - 1] where words.indices.contains(i) {
            if let n = Int(words[i].prefix { $0.isNumber }), (1...12).contains(n) { return n }
        }
        return nil
    }
}
