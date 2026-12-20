import Foundation
import CryptoKit

/// Last successful display data. A cache miss never initiates a network request.
public struct KiaPageCache: Sendable {
    public struct Entry<Value: Codable>: Codable {
        public let date: Date
        public let value: Value
    }

    private let accountFolder: URL
    private let folder: URL

    public init(account: UUID, vehicle: String? = nil, root: URL = .applicationSupportDirectory) {
        accountFolder = root.appendingPathComponent("KiaOffline-v1", isDirectory: true)
            .appendingPathComponent(account.uuidString, isDirectory: true)
        let scope = vehicle.map { SHA256.hash(data: Data($0.utf8)).map { String(format: "%02x", $0) }.joined() }
        folder = accountFolder.appendingPathComponent(scope ?? "account", isDirectory: true)
    }

    public func load<T: Codable>(_ key: String, as: T.Type) -> Entry<T>? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(key)) else { return nil }
        return try? PropertyListDecoder().decode(Entry<T>.self, from: data)
    }

    @discardableResult
    public func save<T: Codable>(_ value: T, as key: String, date: Date = .now) -> Bool {
        do {
            let data = try PropertyListEncoder().encode(Entry(date: date, value: value))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var url = folder
            var flags = URLResourceValues()
            flags.isExcludedFromBackup = true
            try url.setResourceValues(flags)
            try data.write(to: folder.appendingPathComponent(key), options: [.atomic, .completeFileProtection])
            return true
        } catch {
            BBLogger.warning(.app, "Unable to persist offline page")
            return false
        }
    }

    public func responses() -> [KiaResponseFields] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasPrefix("response-") }.compactMap {
            load($0, as: KiaResponseFields.self)?.value
        }
    }

    public func removeAccount() {
        try? FileManager.default.removeItem(at: accountFolder)
    }
}
