import CryptoKit
import Foundation

/// The last good answer to every GET, so the app can show the last known state (marked
/// "not live") when the gateway can't be reached. Kept per gateway and per account, with
/// iOS file protection, and wiped when the phone unpairs or signs out.
enum OfflineCache {
    private static let lock = NSLock()
    private static var servedSince: Date?

    private static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DAX/offline", isDirectory: true)
    }

    private static func file(_ path: String, _ config: DAXServerConfig) -> URL {
        let account = SHA256.hash(data: Data((config.baseURL.absoluteString + "|" + config.token).utf8))
            .prefix(8).map { String(format: "%02x", $0) }.joined()
        let name = SHA256.hash(data: Data(path.utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent(account, isDirectory: true).appendingPathComponent(name + ".json")
    }

    static func save(_ data: Data, path: String, config: DAXServerConfig) {
        let url = file(path, config)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic, .completeFileProtection])
    }

    /// The cached answer and when it was saved.
    static func load(path: String, config: DAXServerConfig) -> (Data, Date)? {
        let url = file(path, config)
        guard let data = try? Data(contentsOf: url),
              let date = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        else { return nil }
        lock.lock(); defer { lock.unlock() }
        servedSince = min(servedSince ?? date, date)
        return (data, date)
    }

    /// Call before a refresh; afterwards `takeServedSince()` says whether anything came from the cache.
    static func beginRefresh() { lock.lock(); servedSince = nil; lock.unlock() }
    static func takeServedSince() -> Date? { lock.lock(); defer { lock.unlock() }; return servedSince }

    static func wipe() { try? FileManager.default.removeItem(at: root) }
}
