import Foundation

/// A place on the road a rider wants to know about beforehand. Speed cameras are none: in Germany a
/// rider may not use a device that shows them, by whatever name.
public struct Hazard: Equatable {
    public enum Kind: Int, CaseIterable {
        // up to seven also as a mark of a whole road (`RouteGraph.Flags.hazard`)
        case animals = 1, rocks, slippery, ford
        case levelCrossing = 8, bump, cattleGrid
        /// From the road's surface.
        case unpaved, badRoad, cobbles
    }

    static let fuel = 100

    /// On a node: the kind's number, or `fuel`.
    static func kind(onNode tag: (OsmKey) -> String) -> Int? {
        if tag(.amenity) == "fuel" { return fuel }
        if tag(.railway) == "level_crossing" { return Kind.levelCrossing.rawValue }
        if let k = kind(onWay: tag) { return k }
        switch tag(.trafficCalming) {
        case "bump", "hump", "table", "cushion", "mini_bumps", "rumble_strip", "dip", "double_dip": return Kind.bump.rawValue
        default: break
        }
        if tag(.barrier) == "cattle_grid" { return Kind.cattleGrid.rawValue }
        // German signs: 142 game, 115/101-15 falling rocks, 114 slippery
        for sign in tag(.trafficSign).split(whereSeparator: { ",;".contains($0) }) {
            let s = sign.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "DE:", with: "")
            if s == "142" || s.hasPrefix("142-") { return Kind.animals.rawValue }
            if s == "114" { return Kind.slippery.rawValue }
            if s == "115" || s.hasPrefix("115-") || s.hasPrefix("101-15") { return Kind.rocks.rawValue }
        }
        return nil
    }

    /// On a whole way, 1...7.
    static func kind(onWay tag: (OsmKey) -> String) -> Int? {
        if ["yes", "stepping_stones"].contains(tag(.ford)) { return Kind.ford.rawValue }
        switch tag(.hazard) {
        case "animal_crossing", "wild_animals", "animals": return Kind.animals.rawValue
        case "falling_rocks", "rock_slide", "landslide", "fallen_rocks": return Kind.rocks.rawValue
        case "slippery_road", "slippery", "ice", "loose_gravel": return Kind.slippery.rawValue
        default: return nil
        }
    }
}
