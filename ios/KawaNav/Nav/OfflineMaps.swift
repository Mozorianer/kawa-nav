import Foundation
import KawaNavCore
import UIKit

/// The offline maps: OpenStreetMap regions from Geofabrik, turned into KawaNav's own road network on the
/// phone. With one, routes, round trips and the turns of imported routes are worked out here, without a
/// network, and hazards, surface, speed limits and petrol stations are known. Nothing is loaded before the
/// rider taps for it. Main thread only.
final class OfflineMaps: ObservableObject {

    struct Map: Codable, Identifiable, Equatable {
        /// Geofabrik's, "brandenburg".
        let id: String
        let name: String
        let bytes: Int
        /// When it was loaded.
        let date: Date
    }

    enum Step: Equatable { case loading, converting }

    struct Job: Equatable {
        let region: MapRegion
        var step = Step.loading
        /// 0...1, nil while it is not known.
        var done: Double?
        var bytes: Int64 = 0
    }

    private static let index = URL(string: "https://download.geofabrik.de/index-v1.json")!
    private static let listKey = "offlineMaps"

    @Published private(set) var maps: [Map] = []
    @Published private(set) var regions: [MapRegion] = []
    @Published private(set) var loadingList = false
    @Published private(set) var job: Job?
    @Published var error: String?
    /// The roads of all maps together, nil without one.
    @Published private(set) var graph: RouteGraph?

    private let folder = URL.applicationSupportDirectory.appending(path: "Maps", directoryHint: .isDirectory)
    private var work: Task<Void, Never>?

    init() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var f = folder
        try? f.setResourceValues(values)
        if let data = UserDefaults.standard.data(forKey: OfflineMaps.listKey), let list = try? JSONDecoder().decode([Map].self, from: data) {
            maps = list.filter { FileManager.default.fileExists(atPath: file($0.id).path) }
        }
        // maps on the disk the list does not know: the list was lost, the maps need not be loaded again
        for url in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? [] where url.pathExtension == "graph" {
            let id = url.deletingPathExtension().lastPathComponent
            guard !maps.contains(where: { file($0.id).lastPathComponent == url.lastPathComponent }) else { continue }
            maps.append(Map(id: id, name: id.prefix(1).uppercased() + id.dropFirst(), bytes: (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0, date: Date()))
        }
        open()
    }

    private func file(_ id: String) -> URL { folder.appending(path: id.replacingOccurrences(of: "/", with: "_") + ".graph") }

    private func open() {
        let g = RouteGraph(maps.map { file($0.id) })
        graph = g.isEmpty ? nil : g
    }

    private func keep() {
        UserDefaults.standard.set(try? JSONEncoder().encode(maps), forKey: OfflineMaps.listKey)
        open()
    }

    // MARK: the list

    func loadList() {
        guard regions.isEmpty, !loadingList else { return }
        loadingList = true
        error = nil
        Task { @MainActor in
            defer { loadingList = false }
            guard let (data, response) = try? await URLSession(configuration: .ephemeral).data(from: OfflineMaps.index),
                  (response as? HTTPURLResponse)?.statusCode == 200 else {
                error = String(localized: "The list of maps could not be loaded.")
                return
            }
            let list = await Task.detached { MapRegion.list(data) }.value
            if list.isEmpty { error = String(localized: "The list of maps could not be loaded.") }
            regions = list
        }
    }

    // MARK: a map

    @MainActor
    func load(_ region: MapRegion) {
        guard job == nil else { return }
        job = Job(region: region)
        error = nil
        UIApplication.shared.isIdleTimerDisabled = true
        // some minutes more when the rider leaves the app
        let background = UIApplication.shared.beginBackgroundTask(withName: "map") {}
        work = Task { @MainActor in
            let raw = folder.appending(path: "download.osm.pbf")
            defer {
                try? FileManager.default.removeItem(at: raw)
                job = nil
                work = nil
                UIApplication.shared.isIdleTimerDisabled = false
                UIApplication.shared.endBackgroundTask(background)
            }
            do {
                try? FileManager.default.removeItem(at: raw)
                try await Download(to: raw) { [weak self] done, bytes in
                    DispatchQueue.main.async {
                        guard self?.job?.step == .loading else { return }
                        self?.job?.done = done
                        self?.job?.bytes = bytes
                    }
                }.run(region.url)
                try Task.checkCancellation()
                job?.step = .converting
                job?.done = 0
                let target = file(region.id)
                try await convert(raw, to: target)
                let size = (try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                maps.removeAll { $0.id == region.id }
                maps.append(Map(id: region.id, name: region.name, bytes: size, date: Date()))
                maps.sort { $0.name < $1.name }
                keep()
            } catch is CancellationError {
            } catch is MapImporter.Cancelled {
            } catch let e as URLError where e.code == .cancelled {
            } catch is MapImporter.TooLarge {
                error = String(localized: "This region is too large for the phone. Choose a part of it.")
            } catch let e as URLError {
                error = e.localizedDescription
            } catch let e as CocoaError where e.code == .fileWriteOutOfSpace {
                error = String(localized: "There is not enough free space on the phone.")
            } catch {
                self.error = String(localized: "The map could not be read. Try again later.")
            }
        }
    }

    private func convert(_ raw: URL, to target: URL) async throws {
        let share: [MapImporter.Step: (from: Double, size: Double)] =
            [.roads: (0, 0.45), .points: (0.45, 0.35), .building: (0.8, 0.1), .bends: (0.9, 0.1)]
        let flag = Flag()
        // the importer's own threads do not know the task: they ask the flag
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            _ = try MapImporter(raw, progress: { step, done in
                let s = share[step] ?? (0, 0)
                DispatchQueue.main.async { if self?.job?.step == .converting { self?.job?.done = s.from + s.size * done } }
            }, cancelled: { flag.isSet }).run(to: target)
        }
        try await withTaskCancellationHandler { try await task.value } onCancel: { flag.set() }
    }

    func cancel() { work?.cancel() }

    func delete(_ map: Map) {
        maps.removeAll { $0.id == map.id }
        keep()
        // the file is still mapped where a route is being worked out: that goes on, the space comes free after it
        try? FileManager.default.removeItem(at: file(map.id))
    }
}

/// Set from one thread, read from others.
final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false

    var isSet: Bool { lock.withLock { on } }
    func set() { lock.withLock { on = true } }
}

/// One file to disk, with its progress.
private final class Download: NSObject, URLSessionDownloadDelegate {
    private let target: URL
    private let progress: (Double?, Int64) -> Void
    private var done: CheckedContinuation<Void, Error>?
    private var failure: Error?
    private var told = Date.distantPast

    init(to target: URL, progress: @escaping (Double?, Int64) -> Void) {
        self.target = target
        self.progress = progress
    }

    func run(_ url: URL) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 60
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: url)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                done = c
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite total: Int64) {
        guard Date().timeIntervalSince(told) > 0.3 else { return }
        told = Date()
        progress(total > 0 ? Double(totalBytesWritten) / Double(total) : nil, totalBytesWritten)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // the file is gone when this returns
        if (downloadTask.response as? HTTPURLResponse)?.statusCode != 200 {
            failure = URLError(.badServerResponse)
        } else {
            do { try FileManager.default.moveItem(at: location, to: target) } catch { failure = error }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let e = error ?? failure { done?.resume(throwing: e) } else { done?.resume() }
        done = nil
    }
}
