import Foundation
import KawaNavCore

/// The words for what the offline maps know: maneuvers, bends, hazards. Short, for the ear in a helmet.
enum Sentences {

    static func maneuver(_ s: Instructions.Step) -> String {
        let l = s.left
        if s.kind == .roundabout {
            return s.road.isEmpty ? String(localized: "At the roundabout, take exit \(s.exit)")
                : String(localized: "At the roundabout, take exit \(s.exit) onto \(s.road)")
        }
        if s.road.isEmpty {
            switch s.kind {
            case .turn: return l ? String(localized: "Turn left") : String(localized: "Turn right")
            case .sharp: return l ? String(localized: "Sharp left") : String(localized: "Sharp right")
            case .slight: return l ? String(localized: "Slight left") : String(localized: "Slight right")
            case .keep: return l ? String(localized: "Keep left") : String(localized: "Keep right")
            case .ramp: return l ? String(localized: "Take the ramp on the left") : String(localized: "Take the ramp on the right")
            case .exit: return l ? String(localized: "Take the exit on the left") : String(localized: "Take the exit on the right")
            case .merge: return String(localized: "Merge")
            case .uTurn, .roundabout: return String(localized: "Turn round")
            }
        }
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
