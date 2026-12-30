import Foundation
import KawaNavCore

/// The words for what the offline maps know: maneuvers, bends, hazards. Short, for the ear in a helmet.
enum Sentences {

    /// The app's language is German: road names get their article then.
    static let german = Bundle.main.preferredLocalizations.first?.hasPrefix("de") ?? false

    /// For the voice: "turn right onto …" with the road's short name.
    static func spoken(_ s: Instructions.Step) -> Spoken {
        guard !s.voiceRoad.isEmpty, s.kind != .uTurn else { return Spoken(action: action(s)) }
        return Spoken(action: action(s), onto: german ? Spoken.germanOnto(s.voiceRoad) : String(localized: " onto \(s.voiceRoad)"))
    }

    /// The first time with its distance and the road; at the turn itself short, when that was said.
    static func spoken(_ m: Maneuver, then: Maneuver?, in metres: Int?, known: Bool) -> String {
        let s = Spoken(m), words = Spoken.afterWords(metres == nil && known ? s.action : s.whole, german: german)
        let text = metres.map { String(localized: "In \($0) metres, \(words)") } ?? String(localized: "Now \(words)")
        guard let then, !then.instruction.isEmpty else { return text }
        return text + String(localized: ", then \(Spoken.afterWords(Spoken(then).action, german: german))")
    }

    static func maneuver(_ s: Instructions.Step) -> String {
        let l = s.left
        if s.road.isEmpty { return action(s) }
        if s.kind == .roundabout { return String(localized: "At the roundabout, take exit \(s.exit) onto \(s.road)") }
        let road = s.road
        switch s.kind {
        case .turn: return l ? String(localized: "Turn left onto \(road)") : String(localized: "Turn right onto \(road)")
        case .sharp: return l ? String(localized: "Sharp left onto \(road)") : String(localized: "Sharp right onto \(road)")
        case .slight: return l ? String(localized: "Slight left onto \(road)") : String(localized: "Slight right onto \(road)")
        case .keep: return l ? String(localized: "Keep left onto \(road)") : String(localized: "Keep right onto \(road)")
        case .ramp: return l ? String(localized: "Take the ramp on the left onto \(road)") : String(localized: "Take the ramp on the right onto \(road)")
        case .exit: return l ? String(localized: "Take the exit on the left onto \(road)") : String(localized: "Take the exit on the right onto \(road)")
        case .merge: return String(localized: "Merge onto \(road)")
        case .uTurn, .roundabout: return String(localized: "Turn round")
        }
    }

    /// The maneuver without its road.
    private static func action(_ s: Instructions.Step) -> String {
        let l = s.left
        switch s.kind {
        case .turn: return l ? String(localized: "Turn left") : String(localized: "Turn right")
        case .sharp: return l ? String(localized: "Sharp left") : String(localized: "Sharp right")
        case .slight: return l ? String(localized: "Slight left") : String(localized: "Slight right")
        case .keep: return l ? String(localized: "Keep left") : String(localized: "Keep right")
        case .ramp: return l ? String(localized: "Take the ramp on the left") : String(localized: "Take the ramp on the right")
        case .exit: return l ? String(localized: "Take the exit on the left") : String(localized: "Take the exit on the right")
        case .merge: return String(localized: "Merge")
        case .uTurn: return String(localized: "Turn round")
        case .roundabout: return String(localized: "At the roundabout, take exit \(s.exit)")
        }
    }

    static func hazard(_ k: Hazard.Kind) -> String {
        switch k {
        case .animals: return String(localized: "Wild animals")
        case .rocks: return String(localized: "Falling rocks")
        case .slippery: return String(localized: "Slippery road")
        case .ford: return String(localized: "Ford")
        case .levelCrossing: return String(localized: "Level crossing")
        case .bump: return String(localized: "Speed bump")
        case .cattleGrid: return String(localized: "Cattle grid")
        case .unpaved: return String(localized: "Gravel")
        case .badRoad: return String(localized: "Bad road surface")
        case .cobbles: return String(localized: "Cobblestones")
        }
    }

    static func symbol(_ k: Hazard.Kind) -> String {
        switch k {
        case .animals: return "hare.fill"
        case .rocks: return "mountain.2.fill"
        case .slippery: return "drop.fill"
        case .ford: return "water.waves"
        case .levelCrossing: return "tram.fill"
        case .bump, .badRoad: return "exclamationmark.triangle.fill"
        case .cattleGrid: return "line.3.horizontal"
        case .unpaved: return "circle.grid.3x3.fill"
        case .cobbles: return "square.grid.3x3.fill"
        }
    }

    static func bend(_ b: Bend) -> String {
        switch b.severity {
        case 3: return b.isRight ? String(localized: "Hairpin right") : String(localized: "Hairpin left")
        case 2: return b.isRight ? String(localized: "Sharp bend right") : String(localized: "Sharp bend left")
        default: return b.isRight ? String(localized: "Bend right") : String(localized: "Bend left")
        }
    }

    static func what(_ n: RoadAlerts.Notice) -> String {
        switch n.what {
        case .bend(let b, _): return bend(b)
        case .spot(let s): return hazard(s.kind)
        }
    }

    /// "Slow down, hairpin left in 200 metres".
    static func spoken(_ n: RoadAlerts.Notice) -> String {
        let text = what(n), metres = max(50, Int((n.distance / 50).rounded()) * 50)
        if case .bend(_, tooFast: true) = n.what { return String(localized: "Slow down: \(text) in \(metres) metres") }
        return String(localized: "\(text) in \(metres) metres")
    }
}
