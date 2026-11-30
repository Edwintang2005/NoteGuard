import Foundation

/// Where each notebook was last being read, so it reopens there instead of on page 1. Kept in
/// this device's UserDefaults by file path (the most recent few hundred notebooks).
nonisolated final class ReadingPositions: @unchecked Sendable {
    struct Position: Codable, Equatable {
        /// Page index (0-based) and the point on that page at the top of the screen.
        var page: Int
        var x: Double
        var y: Double
        var updated = Date()

        static func == (a: Position, b: Position) -> Bool { a.page == b.page && a.x == b.x && a.y == b.y }
    }

    static let shared = ReadingPositions()

    private let defaults: UserDefaults
    private let key: String
    private let limit: Int
    private let lock = NSLock()

    init(defaults: UserDefaults = .standard, key: String = "NoteGuard.readingPositions", limit: Int = 300) {
        self.defaults = defaults
        self.key = key
        self.limit = limit
    }

    func position(for url: URL) -> Position? {
        lock.withLock { load()[Self.path(url)] }
    }

    func save(_ position: Position, for url: URL) {
        lock.withLock {
            var all = load()
            all[Self.path(url)] = position
            if all.count > limit {
                // Forget the notebooks read longest ago.
                let oldest = all.sorted { $0.value.updated < $1.value.updated }.prefix(all.count - limit)
                for (path, _) in oldest { all[path] = nil }
            }
            store(all)
        }
    }

    func forget(_ url: URL) {
        lock.withLock {
            var all = load()
            guard all.removeValue(forKey: Self.path(url)) != nil else { return }
            store(all)
        }
    }

    /// The notebook was renamed or moved: keep its place.
    func move(from old: URL, to new: URL) {
        lock.withLock {
            var all = load()
            guard let position = all.removeValue(forKey: Self.path(old)) else { return }
            all[Self.path(new)] = position
            store(all)
        }
    }

    /// The file's path without the app's own container ID, which iOS changes when the app is
    /// updated or reinstalled (so notebooks in NoteGuard's own folder keep their place).
    static func path(_ url: URL) -> String {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        return path.replacing(containerID, with: { "/\($0.output.1)/*/" })
    }

    private nonisolated(unsafe) static let containerID =
        /\/(Application|AppGroup)\/[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\//

    private func load() -> [String: Position] {
        guard let data = defaults.data(forKey: key) else { return [:] }
        return (try? JSONDecoder().decode([String: Position].self, from: data)) ?? [:]
    }

    private func store(_ all: [String: Position]) {
        if let data = try? JSONEncoder().encode(all) { defaults.set(data, forKey: key) }
    }
}
