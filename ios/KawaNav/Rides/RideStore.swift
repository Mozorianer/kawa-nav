import Foundation
import KawaNavCore

/// The recorded rides, on the phone only: per ride a table with its seconds (`.csv`) and its summary
/// (`.json`). They hold GPS tracks, so they are left out of the iCloud backup; a ride leaves the phone
/// only when the rider shares it.
final class RideStore {
    private let folder: URL
    private var handle: FileHandle?

    init() {
        folder = URL.applicationSupportDirectory.appending(path: "Rides", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var f = folder
        try? f.setResourceValues(values)
    }

    private func table(_ id: String) -> URL { folder.appending(path: id + ".csv") }
    private func summary(_ id: String) -> URL { folder.appending(path: id + ".json") }

    /// All rides, the newest first.
    func list() -> [RideSummary] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(RideSummary.self, from: Data(contentsOf: $0)) }
            .sorted { $0.start > $1.start }
    }

    func save(_ ride: RideSummary) {
        try? JSONEncoder().encode(ride).write(to: summary(ride.id), options: .atomic)
    }

    /// Opens the ride's table for appending; false when the phone has no room for it.
    func open(_ id: String) -> Bool {
        close()
        let url = table(id)
        if !FileManager.default.fileExists(atPath: url.path) {
            guard (try? Data((RideSample.header + "\n").utf8).write(to: url)) != nil else { return false }
        }
        handle = try? FileHandle(forWritingTo: url)
        _ = try? handle?.seekToEnd()
        // a line cut off when the app was ended must not swallow the next one
        try? handle?.write(contentsOf: Data("\n".utf8))
        return handle != nil
    }

    func append(_ s: RideSample) {
        try? handle?.write(contentsOf: Data((s.line + "\n").utf8))
    }

    func close() {
        try? handle?.close()
        handle = nil
    }

    func samples(_ id: String) -> [RideSample] {
        (try? String(contentsOf: table(id), encoding: .utf8)).map(RideSample.parse) ?? []
    }

    func delete(_ id: String) {
        try? FileManager.default.removeItem(at: table(id))
        try? FileManager.default.removeItem(at: summary(id))
    }
}
