import Foundation

/// The app's log on disk, so it is still there after the app was closed: two files, the newer one starting
/// again when it is full. Written on a queue of its own.
public final class LogFile {
    private let now: URL, before: URL
    private let limit: Int
    private var size = 0
    private var handle: FileHandle?
    private let queue = DispatchQueue(label: "kawanav.log")
    private let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    public init(folder: URL, limit: Int = 3_000_000) {
        now = folder.appendingPathComponent("log.txt")
        before = folder.appendingPathComponent("log-before.txt")
        self.limit = limit
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        queue.sync { open() }
    }

    private func open() {
        if !FileManager.default.fileExists(atPath: now.path) { _ = FileManager.default.createFile(atPath: now.path, contents: nil) }
        handle = try? FileHandle(forWritingTo: now)
        size = Int((try? handle?.seekToEnd()) ?? 0)
    }

    /// Writes the line down and returns it with its time.
    @discardableResult
    public func add(_ line: String, at time: Date = Date()) -> String {
        let full = stamp.string(from: time) + "  " + line
        queue.async { [self] in
            if size > limit {
                try? handle?.close()
                try? FileManager.default.removeItem(at: before)
                try? FileManager.default.moveItem(at: now, to: before)
                open()
            }
            let data = Data((full + "\n").utf8)
            guard (try? handle?.write(contentsOf: data)) != nil else { return }
            size += data.count
        }
        return full
    }

    /// Everything written so far, the oldest first.
    public func text() -> String {
        queue.sync {
            [before, now].compactMap { try? Data(contentsOf: $0) }.map { String(decoding: $0, as: UTF8.self) }.joined()
        }
    }

    public func last(_ count: Int) -> [String] {
        text().split(separator: "\n").suffix(count).map(String.init)
    }

    public func clear() {
        queue.sync {
            try? handle?.close()
            try? FileManager.default.removeItem(at: before)
            try? FileManager.default.removeItem(at: now)
            open()
        }
    }
}
