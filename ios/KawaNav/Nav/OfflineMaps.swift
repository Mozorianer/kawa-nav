import Foundation
import KawaNavCore
import UIKit

/// The offline maps: OpenStreetMap regions from Geofabrik, turned into KawaNav's own road network on the
/// phone. With one, routes, round trips and the turns of imported routes are worked out here, without a
/// network, and hazards, surface, speed limits and petrol stations are known. Nothing is loaded before the
/// rider taps for it. Main thread only: the importer's threads hand their progress over to it, hence `Sendable`.
final class OfflineMaps: ObservableObject, @unchecked Sendable {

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
        /// Which one of how many.
        var number = 1, count = 1
    }

    private static let listKey = "offlineMaps"

    @Published private(set) var maps: [Map] = []
    @Published private(set) var catalog = MapCatalog()
    @Published private(set) var loadingList = false
    @Published private(set) var job: Job?
    /// Waiting for their turn, after the one being loaded.
    @Published private(set) var queue: [MapRegion] = []
    /// Not loaded, for want of a network or because they could not be read.
    @Published private(set) var missing: [MapRegion] = []
    @Published var error: String?
    /// The roads of all maps together, nil without one.
    @Published private(set) var graph: RouteGraph?
    /// What the maps show and know besides the roads. Empty for maps of an earlier version, until they are loaded again.
    private(set) var sheets: [MapSheet] = []
    /// Draws them, nil without a map.
    private(set) var painter: MapPainter?
    /// The rider's choice between KawaNav's own map and Apple's.
    @Published var look = RideMapView.Look(rawValue: UserDefaults.standard.integer(forKey: "mapLook")) ?? .own {
        didSet { UserDefaults.standard.set(look.rawValue, forKey: "mapLook") }
    }

    private let folder = URL.applicationSupportDirectory.appending(path: "Maps", directoryHint: .isDirectory)
    private var work: Task<Void, Never>?
    private var opening = 0
    /// Waiting for the list.
    private var listed: [() -> Void] = []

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
        // many maps take a moment, which the start of the app does not wait for
        if maps.count > 3 { openAgain() } else { open() }
    }

    private func file(_ id: String) -> URL { folder.appending(path: id.replacingOccurrences(of: "/", with: "_") + ".graph") }

    private func sheet(_ id: String) -> URL { file(id).deletingPathExtension().appendingPathExtension("sheet") }

    private func open() { use(RouteGraph(maps.map { file($0.id) }), maps.compactMap { MapSheet(sheet($0.id)) }) }

    private func use(_ g: RouteGraph, _ sheets: [MapSheet]) {
        self.sheets = sheets
        painter = g.isEmpty ? nil : MapPainter(graph: g, sheets: sheets)
        graph = g.isEmpty ? nil : g // published: last
    }

    /// Off the main thread: joining the borders of many maps takes a moment.
    private func openAgain() {
        opening += 1
        let turn = opening, files = maps.map { file($0.id) }, others = maps.map { sheet($0.id) }
        Task { @MainActor in
            let (g, s) = await Task.detached(priority: .userInitiated) { (RouteGraph(files), others.compactMap(MapSheet.init)) }.value
            if turn == opening { use(g, s) }
        }
    }

    /// Maps of an earlier version, without the look and the places: loading them again adds both.
    var outdated: [Map] { maps.filter { !FileManager.default.fileExists(atPath: sheet($0.id).path) } }

    /// Ids of what is on the phone.
    var loaded: Set<String> { Set(maps.map(\.id)) }

    private func keep() {
        UserDefaults.standard.set(try? JSONEncoder().encode(maps), forKey: OfflineMaps.listKey)
        openAgain()
    }

    // MARK: the list

    /// Reads the list of regions, which comes with the app: nothing is asked of a server for it.
    @MainActor
    func loadList(then: (() -> Void)? = nil) {
        guard catalog.isEmpty else {
            then?()
            return
        }
        if let then { listed.append(then) }
        guard !loadingList else { return }
        loadingList = true
        Task { @MainActor in
            catalog = await Task.detached(priority: .userInitiated) {
                guard let url = Bundle.main.url(forResource: "MapRegions", withExtension: "json"), let data = try? Data(contentsOf: url) else { return MapCatalog() }
                return MapCatalog(MapRegion.list(data), largest: MapCatalog.largest(memory: ProcessInfo.processInfo.physicalMemory))
            }.value
            loadingList = false
            listed.forEach { $0() }
            listed = []
        }
    }

    // MARK: loading

    /// A map takes about this part of its download on the phone.
    static let kept = 0.3

    /// Loads these one after the other, behind those already waiting.
    @MainActor
    func load(_ ids: [String]) {
        var known = Set(queue.map(\.id))
        if let job { known.insert(job.region.id) }
        let new = ids.filter { known.insert($0).inserted }.compactMap { catalog[$0] }
        guard !new.isEmpty else { return }
        let all = queue + new
        let need = Double(all.compactMap(\.megabytes).max() ?? 0) + Double(all.compactMap(\.megabytes).reduce(0, +)) * OfflineMaps.kept
        let free = (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        if let free, Double(free) / 1e6 < need {
            error = String(localized: "There is not enough free space on the phone.")
            return
        }
        error = nil
        missing.removeAll { r in new.contains { $0.id == r.id } }
        queue = all
        job?.count += new.count
        if work == nil { work = Task { @MainActor in await self.loadQueue() } }
    }

    /// Those that were not loaded, once more.
    @MainActor
    func loadMissing() { load(missing.map(\.id)) }

    /// All maps on the phone anew.
    @MainActor
    func update() {
        loadList { [weak self] in Task { @MainActor in if let self { self.load(self.maps.map(\.id)) } } }
    }

    @MainActor
    private func loadQueue() async {
        UIApplication.shared.isIdleTimerDisabled = true
        // a moment more when the rider leaves the app; what is open then goes on when they are back
        var background = UIBackgroundTaskIdentifier.invalid
        background = UIApplication.shared.beginBackgroundTask(withName: "map") {
            UIApplication.shared.endBackgroundTask(background)
            background = .invalid
        }
        var number = 0
        while !queue.isEmpty && !Task.isCancelled {
            let region = queue.removeFirst()
            number += 1
            job = Job(region: region, number: number, count: number + queue.count)
            if await !load(region) {
                missing.append(region)
                // without a network the others fail too
                if !Task.isCancelled && offline {
                    missing += queue
                    queue = []
                }
            }
        }
        if Task.isCancelled { missing = [] }
        queue = []
        job = nil
        work = nil
        UIApplication.shared.isIdleTimerDisabled = false
        if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
    }

    /// The last failure was the connection's.
    private var offline = false

    /// False when it did not work.
    @MainActor
    private func load(_ region: MapRegion) async -> Bool {
        offline = false
        let raw = folder.appending(path: "download.osm.pbf")
        defer { try? FileManager.default.removeItem(at: raw) }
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
            try await convert(raw, to: target, and: sheet(region.id))
            let size = [target, sheet(region.id)].reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
            maps.removeAll { $0.id == region.id }
            maps.append(Map(id: region.id, name: region.title, bytes: size, date: Date()))
            maps.sort { $0.name < $1.name }
            keep()
            return true
        } catch is CancellationError {
        } catch is MapImporter.Cancelled {
        } catch let e as URLError where e.code == .cancelled {
        } catch is MapImporter.TooLarge {
            error = String(localized: "\(region.name): too large for the phone.")
        } catch let e as URLError {
            error = e.localizedDescription
            offline = e.code != .badServerResponse
        } catch let e as CocoaError where e.code == .fileWriteOutOfSpace {
            error = String(localized: "There is not enough free space on the phone.")
            offline = true
        } catch {
            self.error = String(localized: "\(region.name): the map could not be read. Try again later.")
        }
        return false
    }

    private func convert(_ raw: URL, to target: URL, and sheet: URL) async throws {
        let share: [MapImporter.Step: (from: Double, size: Double)] =
            [.roads: (0, 0.3), .points: (0.3, 0.2), .building: (0.5, 0.07), .bends: (0.57, 0.08), .map: (0.65, 0.35)]
        let flag = Flag()
        // the importer's own threads do not know the task: they ask the flag
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            let importer = MapImporter(raw, progress: { step, done in
                let s = share[step] ?? (0, 0)
                DispatchQueue.main.async { if self?.job?.step == .converting { self?.job?.done = s.from + s.size * done } }
            }, cancelled: { flag.isSet })
            try importer.run(to: target)
            try importer.writeSheet(roads: target, to: sheet)
        }
        try await withTaskCancellationHandler { try await task.value } onCancel: { flag.set() }
    }

    /// Ends it all: the map being loaded and those waiting.
    func cancel() { work?.cancel() }

    func delete(_ map: Map) {
        maps.removeAll { $0.id == map.id }
        keep()
        // the file is still mapped where a route is being worked out: that goes on, the space comes free after it
        try? FileManager.default.removeItem(at: file(map.id))
        try? FileManager.default.removeItem(at: sheet(map.id))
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
        var task = session.downloadTask(with: url), left = 5
        while true {
            do {
                let now = task
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { c in
                        done = c
                        now.resume()
                    }
                } onCancel: { now.cancel() }
                return
            } catch let e as URLError where e.code != .cancelled && e.code != .badServerResponse && left > 0 {
                // the connection was lost, or the phone locked: on from where it stopped
                left -= 1
                try await Task.sleep(for: .seconds(2))
                task = e.downloadTaskResumeData.map { session.downloadTask(withResumeData: $0) } ?? session.downloadTask(with: url)
            }
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite total: Int64) {
        guard Date().timeIntervalSince(told) > 0.3 else { return }
        told = Date()
        progress(total > 0 ? Double(totalBytesWritten) / Double(total) : nil, totalBytesWritten)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // the file is gone when this returns
        if ((downloadTask.response as? HTTPURLResponse)?.statusCode).map({ $0 == 200 || $0 == 206 }) != true {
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

extension MapRegion {
    /// Countries in the rider's language, the rest as Geofabrik calls it.
    var title: String {
        if let country, let name = Locale.current.localizedString(forRegionCode: country) { return name }
        switch id {
        case "africa": return String(localized: "Africa")
        case "asia": return String(localized: "Asia")
        case "australia-oceania": return String(localized: "Australia and Oceania")
        case "central-america": return String(localized: "Central America")
        case "europe": return String(localized: "Europe")
        case "north-america": return String(localized: "North America")
        case "south-america": return String(localized: "South America")
        case "russia": return Locale.current.localizedString(forRegionCode: "RU") ?? name
        default: return name
        }
    }

    /// The country's flag, from its two letters.
    var flag: String? {
        guard let code = country ?? (id == "russia" ? "RU" : nil) else { return nil }
        return String(String.UnicodeScalarView(code.unicodeScalars.compactMap { UnicodeScalar(127_397 + $0.value) }))
    }
}
