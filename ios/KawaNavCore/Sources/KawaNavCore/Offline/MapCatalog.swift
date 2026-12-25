import Foundation

/// The regions as a rider looks for them: continent, country, state, district. Only the smallest parts are
/// loaded, so that each fits into a phone's memory; a state or a country stands for all of its parts.
public struct MapCatalog {
    /// Several countries or states in one file, which are all there one by one too.
    static let groups: Set<String> = ["dach", "alps", "britain-and-ireland", "great-britain", "sea",
                                      "us-midwest", "us-northeast", "us-pacific", "us-south", "us-west"]
    /// The largest download a phone with so much memory turns into a road network, megabytes: that takes
    /// up to twice the download's size, and iOS gives an app about half of the memory.
    public static func largest(memory: UInt64) -> Int { Int(Double(memory) / 1e6 * 0.21) }

    public let all: [MapRegion]
    private let byId: [String: MapRegion]
    private let children: [String: [MapRegion]]
    /// The regions to load for each one.
    private let pieces: [String: [String]]

    public init(_ list: [MapRegion] = [], largest: Int = 1000) {
        let list = list.filter { !MapCatalog.groups.contains($0.id) }
        let kids = Dictionary(grouping: list.filter { $0.parentId != nil }, by: { $0.parentId! })
        var found: [String: [String]] = [:]
        func collect(_ r: MapRegion) -> [String] {
            let parts = kids[r.id] ?? []
            // each part's own answer first, also of those another part holds already
            let of = parts.map { (region: $0, ids: collect($0)) }
            let ids: [String]
            if parts.isEmpty {
                ids = r.megabytes ?? 0 <= largest ? [r.id] : []
            } else {
                ids = of.filter { p in !parts.contains { $0.id != p.region.id && $0.covers(p.region) } }.flatMap(\.ids)
            }
            found[r.id] = ids
            return ids
        }
        for r in list where r.parentId == nil { _ = collect(r) }
        all = list
        byId = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        children = kids
        pieces = found
    }

    public var isEmpty: Bool { all.isEmpty }

    public subscript(_ id: String) -> MapRegion? { byId[id] }

    /// Regions with countries in them.
    public var continents: [MapRegion] { all.filter { $0.parentId == nil && $0.country == nil && !parts($0.id).isEmpty && $0.id != "russia" } }

    public func parts(_ id: String) -> [MapRegion] { children[id] ?? [] }

    /// What is loaded for a region: itself, or its smallest parts. Empty when it is too large for a phone.
    public func toLoad(_ id: String) -> [String] { pieces[id] ?? [] }

    /// The country a region is in, or itself.
    public func country(of id: String) -> MapRegion? {
        var at = byId[id]
        while let r = at, let up = r.parentId.flatMap({ byId[$0] }) {
            if up.parentId == nil && up.id != "russia" { return r }
            at = up
        }
        return at
    }

    /// Whether the region is on the phone: itself, or a larger one it is a part of.
    public func isLoaded(_ id: String, _ loaded: Set<String>) -> Bool {
        var at: String? = id
        while let i = at {
            if loaded.contains(i) { return true }
            at = byId[i]?.parentId
        }
        return false
    }

    /// Megabytes to download for these, about; each counted once.
    public func megabytes(_ ids: some Sequence<String>) -> Int { Set(ids).reduce(0) { $0 + (byId[$1]?.megabytes ?? 0) } }

    /// The smallest region to load that holds the place.
    public func around(_ c: Coordinate) -> MapRegion? {
        MapRegion.around(c, all.filter { pieces[$0.id] == [$0.id] })
    }
}
