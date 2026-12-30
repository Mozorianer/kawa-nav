import Foundation
import KawaNavCore

// kawamap <extract.osm.pbf> <name>: writes <name>.graph and <name>.sheet, what the app keeps of an offline map
guard CommandLine.arguments.count == 3 else {
    print("kawamap <extract.osm.pbf> <name>")
    exit(2)
}
let source = URL(fileURLWithPath: CommandLine.arguments[1]), name = CommandLine.arguments[2], start = Date()
let graph = URL(fileURLWithPath: name + ".graph"), sheet = URL(fileURLWithPath: name + ".sheet")
let importer = MapImporter(source)
let roads = try importer.run(to: graph)
print("\(roads) roads after \(Int(Date().timeIntervalSince(start))) s")
try importer.writeSheet(roads: graph, to: sheet)
print("done after \(Int(Date().timeIntervalSince(start))) s")
