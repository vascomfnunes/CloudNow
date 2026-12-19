import Foundation

actor LunaCatalogCache {
    static let shared = LunaCatalogCache()

    private let fileURL: URL

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.fileURL = caches.appending(path: "LunaCatalogCache.json")
        }
    }

    func loadAll() -> [String: LunaCatalogSnapshot] {
        guard let data = try? Data(contentsOf: fileURL) else { return [:] }
        if let map = try? JSONDecoder().decode([String: LunaCatalogSnapshot].self, from: data) {
            return map
        }
        if let legacy = try? JSONDecoder().decode(LunaCatalogSnapshot.self, from: data) {
            return ["Home": legacy]
        }
        return [:]
    }

    func save(_ snapshot: LunaCatalogSnapshot, for section: String) {
        var all = loadAll()
        all[section] = snapshot
        guard let data = try? JSONEncoder().encode(all) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    func clear() throws {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        try FileManager.default.removeItem(at: fileURL)
    }
}
